#!/usr/bin/env bats
# Tests for record-on-motion: a fake IP Webcam streams prepared frames as MJPEG,
# and the real motion.py records them with the real ffmpeg.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    python3 -c 'import PIL' 2>/dev/null || skip "Pillow not installed"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B"
    export CALLS="$BATS_TEST_TMPDIR/calls" STATE_DIR="$BATS_TEST_TMPDIR/state" MOTION_DIR="$BATS_TEST_TMPDIR/motion"
    printf '#!/bin/sh\necho "termux-notification $*" >> "$CALLS"\n' > "$B/termux-notification"
    chmod +x "$B/"*
    export PATH="$B:$PATH" MOTION_VIDEO=on MOTION_ROUNDS=1 MOTION_CLIP_BEFORE=1 MOTION_CLIP_AFTER=1
}
teardown() { [ -n "${CAM_PID:-}" ] && { kill "$CAM_PID"; wait "$CAM_PID"; } 2>/dev/null; true; }

needs_ffmpeg() { command -v ffmpeg >/dev/null || skip "ffmpeg not installed"; }

# Streams at 10 fps: still for $1 s, a moving white box for $2 s, still for $3 s, then ends
fake_webcam() {
    CAM_PORT=$(with_lib "free_port 18980")
    python3 - "$CAM_PORT" "$@" <<'PY' 3>&- &
import io, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from PIL import Image, ImageDraw
port, still, move, after = int(sys.argv[1]), *map(float, sys.argv[2:5])
def jpeg(x=None):
    im = Image.new("RGB", (321, 240), (60, 60, 60))      # odd width: H.264 needs even sizes
    if x is not None: ImageDraw.Draw(im).rectangle([x, 60, x + 100, 180], fill=(250, 250, 250))
    b = io.BytesIO(); im.save(b, "JPEG"); return b.getvalue()
grey, boxes = jpeg(), [jpeg(x) for x in (0, 40, 80, 120, 160, 200)]
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header("Content-Type", "multipart/x-mixed-replace;boundary=b"); self.end_headers()
        plan = [grey] * int(still * 10) + [boxes[i // 2 % 6] for i in range(int(move * 10))] + [grey] * int(after * 10)
        try:
            for f in plan:
                self.wfile.write(b"--b\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n" % len(f) + f + b"\r\n")
                time.sleep(0.1)
        except OSError: pass
    def log_message(self, *a): pass
ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
PY
    CAM_PID=$!
    export SENSORS_STREAM_URL="http://127.0.0.1:$CAM_PORT/video"
    for _ in $(seq 1 30); do with_lib "port_in_use $CAM_PORT" && return; sleep 0.2; done
    return 1
}

saved() { find "$MOTION_DIR" -name "*.$1" ! -path '*/.work/*'; }
seconds() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1" | cut -d. -f1; }

@test "motion video: saves one clip per movement, starting before it, with photo and alert" {
    needs_ffmpeg; fake_webcam 2 2 3
    run python3 "$ROOT/scripts/camera/motion.py"
    echo "$output"
    [ "$status" -eq 0 ]
    clip=$(saved mp4); photo=$(saved jpg)
    [ "$(echo "$clip" | grep -c mp4)" -eq 1 ]
    [ "${clip%.mp4}" = "${photo%.jpg}" ]
    s=$(seconds "$clip"); [ "$s" -ge 2 ] && [ "$s" -le 5 ]
    # the first frame is from before the movement: no white box yet
    ffmpeg -loglevel error -i "$clip" -frames:v 1 "$BATS_TEST_TMPDIR/first.png"
    python3 -c 'import sys; from PIL import Image; sys.exit(Image.open(sys.argv[1]).convert("L").getextrema()[1] > 120)' "$BATS_TEST_TMPDIR/first.png"
    [ "$(grep -c -- "--image-path $photo" "$CALLS")" -eq 1 ]
    [ -z "$(ls -A "$MOTION_DIR/.work")" ]
}

@test "motion video: a still picture records nothing" {
    fake_webcam 2 0 0
    run python3 "$ROOT/scripts/camera/motion.py"
    [ "$status" -eq 0 ]
    [ -z "$(saved mp4)$(saved jpg)" ]
    [ ! -f "$CALLS" ]
}

@test "motion video: long movement is split; cooldown limits alerts only" {
    needs_ffmpeg; fake_webcam 1 5 0
    MOTION_CLIP_MAX=2 run python3 "$ROOT/scripts/camera/motion.py"
    echo "$output"
    [ "$(saved mp4 | grep -c mp4)" -ge 2 ]
    [ "$(grep -c termux-notification "$CALLS")" -eq 1 ]
}

@test "motion video: stopping the service saves the clip being recorded" {
    needs_ffmpeg; fake_webcam 1 60 0
    MOTION_ROUNDS=0 python3 "$ROOT/scripts/camera/motion.py" > "$BATS_TEST_TMPDIR/log" 2>&1 3>&- &
    pid=$!
    for _ in $(seq 1 50); do grep -q recording "$BATS_TEST_TMPDIR/log" && saved jpg | grep -q jpg && break; sleep 0.2; done
    sleep 1; kill "$pid"; wait "$pid" || true
    cat "$BATS_TEST_TMPDIR/log"
    clip=$(saved mp4); [ -n "$clip" ]
    [ "$(seconds "$clip")" -ge 1 ]
}

@test "motion video: says so when there's no video" {
    export SENSORS_STREAM_URL="http://127.0.0.1:1/video"
    MOTION_ROUNDS=0 python3 "$ROOT/scripts/camera/motion.py" > "$BATS_TEST_TMPDIR/log" 2>&1 3>&- &
    pid=$!
    for _ in $(seq 1 50); do grep -q "video error" "$BATS_TEST_TMPDIR/log" && break; sleep 0.2; done
    kill "$pid"; wait "$pid" || true
    grep -q "IP Webcam" "$BATS_TEST_TMPDIR/log"
}

@test "motion: above MOTION_MAX_MB the oldest files go first, and only its own" {
    d1="$MOTION_DIR/$(date +%F)"; mkdir -p "$d1"
    head -c 600000 /dev/zero > "$d1/000001.mp4"; head -c 600000 /dev/zero > "$d1/000002.mp4"
    head -c 900000 /dev/zero > "$d1/mine.mp4"
    MOTION_MAX_MB=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import motion; motion.prune()' "$ROOT/scripts/camera"
    [ ! -f "$d1/000001.mp4" ]
    [ -f "$d1/000002.mp4" ]
    [ -f "$d1/mine.mp4" ]
}

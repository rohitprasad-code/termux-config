#!/usr/bin/env bats
# Tests for motion alerts and timelapse with a fake camera that hands out
# prepared pictures in order.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B"
    export FRAMES="$BATS_TEST_TMPDIR/frames" CALLS="$BATS_TEST_TMPDIR/calls"
    mkdir -p "$FRAMES"
    # camera: copies frames/1.jpg, 2.jpg, ... in turn (the last one repeats)
    cat > "$B/termux-camera-photo" <<'EOF'
#!/usr/bin/env bash
for a; do out="$a"; done
n=$(( $(cat "$FRAMES/.n" 2>/dev/null || echo 0) + 1 ))
[ -f "$FRAMES/$n.jpg" ] || n=$((n - 1))
echo "$n" > "$FRAMES/.n"
cp "$FRAMES/$n.jpg" "$out"
EOF
    printf '#!/bin/sh\necho "termux-notification $*" >> "$CALLS"\n' > "$B/termux-notification"
    chmod +x "$B/"*
    export PATH="$B:$PATH" STATE_DIR="$BATS_TEST_TMPDIR/state"
}

needs_pil() { python3 -c 'import PIL' 2>/dev/null || skip "Pillow not installed"; }

# frames: 1 = grey, 2 = grey with one noisy pixel, 3 = grey with a big white box
make_frames() {
    python3 - "$FRAMES" <<'EOF'
import sys
from PIL import Image, ImageDraw
d = sys.argv[1]
a = Image.new("RGB", (640, 480), (90, 90, 90)); a.save(f"{d}/1.jpg")
b = a.copy(); b.putpixel((10, 10), (255, 255, 255)); b.save(f"{d}/2.jpg")
c = a.copy(); ImageDraw.Draw(c).rectangle([200, 150, 440, 330], fill=(250, 250, 250)); c.save(f"{d}/3.jpg")
EOF
}

webhook_server() {   # records POSTed bodies to $BATS_TEST_TMPDIR/hook-*
    HOOK_PORT=$(with_lib "free_port 18950")
    python3 - "$HOOK_PORT" "$BATS_TEST_TMPDIR" <<'EOF' 3>&- &
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
port, out = int(sys.argv[1]), sys.argv[2]
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        open(f"{out}/hook-body", "wb").write(body)
        open(f"{out}/hook-title", "w").write(self.headers.get("Title", ""))
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
HTTPServer(("127.0.0.1", port), H).serve_forever()   # the port probe is a connection too
EOF
    HOOK_PID=$!
    for _ in $(seq 1 20); do with_lib "port_in_use $HOOK_PORT" && return; sleep 0.2; done
}
teardown() { [ -n "${HOOK_PID:-}" ] && { kill "$HOOK_PID"; wait "$HOOK_PID"; } 2>/dev/null; true; }

@test "motion: ignores noise, alerts on a real change with photo, notification and webhook" {
    needs_pil; make_frames; webhook_server
    MOTION_DIR="$BATS_TEST_TMPDIR/motion" MOTION_ROUNDS=3 MOTION_INTERVAL=0 MOTION_COOLDOWN=0 \
    MOTION_WEBHOOK="http://127.0.0.1:$HOOK_PORT/topic" \
        run python3 "$ROOT/scripts/camera/motion.py"
    [ "$status" -eq 0 ]
    saved=$(find "$BATS_TEST_TMPDIR/motion" -path '*/.work' -prune -o -name '*.jpg' -print)
    [ "$(echo "$saved" | grep -c jpg)" -eq 1 ]           # frame 2 (noise) didn't alert; frame 3 did
    cmp -s "$saved" "$FRAMES/3.jpg"
    grep -q -- "--image-path $saved" "$CALLS"
    cmp -s "$BATS_TEST_TMPDIR/hook-body" "$FRAMES/3.jpg"
    [ "$(cat "$BATS_TEST_TMPDIR/hook-title")" = "Motion detected" ]
}

@test "motion: cooldown limits alerts; camera errors don't stop it" {
    needs_pil; make_frames
    cp "$FRAMES/1.jpg" "$FRAMES/4.jpg"; cp "$FRAMES/3.jpg" "$FRAMES/5.jpg"   # change, back, change
    MOTION_DIR="$BATS_TEST_TMPDIR/motion" MOTION_ROUNDS=5 MOTION_INTERVAL=0 MOTION_COOLDOWN=3600 \
        run python3 "$ROOT/scripts/camera/motion.py"
    [ "$(find "$BATS_TEST_TMPDIR/motion" -path '*/.work' -prune -o -name '*.jpg' -print | grep -c jpg)" -eq 1 ]

    rm "$BATS_TEST_TMPDIR/bin/termux-camera-photo"
    printf '#!/bin/sh\necho "no camera" >&2; exit 1\n' > "$BATS_TEST_TMPDIR/bin/termux-camera-photo"
    chmod +x "$BATS_TEST_TMPDIR/bin/termux-camera-photo"
    MOTION_DIR="$BATS_TEST_TMPDIR/m2" MOTION_ROUNDS=2 MOTION_INTERVAL=0 \
        run python3 "$ROOT/scripts/camera/motion.py"
    [ "$status" -eq 0 ]
    [[ "$output" == *"camera error: no camera"* ]] || false
}

@test "timelapse: captures frames in the background and stops by itself" {
    make_frames 2>/dev/null || cp /dev/null "$FRAMES/1.jpg"
    [ -s "$FRAMES/1.jpg" ] || echo "fakejpeg" > "$FRAMES/1.jpg"
    export TX_TIMELAPSE_LOCAL=1 TIMELAPSE_DIR="$BATS_TEST_TMPDIR/tl"
    run "$ROOT/tx" timelapse start garden --every 2s --for 3s
    [ "$status" -eq 0 ]
    run "$ROOT/tx" timelapse start garden --every 2s
    [[ "$output" == *"already running"* ]] || false
    sleep 5
    n=$(find "$TIMELAPSE_DIR/garden/frames" -name '*.jpg' | wc -l)
    [ "$n" -ge 2 ]
    run "$ROOT/tx" timelapse list
    [[ "$output" == *garden*stopped* ]] || false
    if command -v ffmpeg >/dev/null && python3 -c 'import PIL' 2>/dev/null; then
        "$ROOT/tx" timelapse make garden --fps 2 >/dev/null
        [ -s "$TIMELAPSE_DIR/garden/garden.mp4" ]
    fi
}

@test "timelapse: rejects bad names, durations and too-short intervals" {
    export TX_TIMELAPSE_LOCAL=1 TIMELAPSE_DIR="$BATS_TEST_TMPDIR/tl"
    run "$ROOT/tx" timelapse start Bad_Name --every 10s;   [ "$status" -ne 0 ]
    run "$ROOT/tx" timelapse start ok --every soon;        [ "$status" -ne 0 ]
    run "$ROOT/tx" timelapse start ok --every 1s
    [[ "$output" == *"at least 2s"* ]] || false
    run "$ROOT/tx" timelapse start ok;                      [ "$status" -ne 0 ]
    run "$ROOT/tx" timelapse make ok
    [[ "$output" == *"need at least 2"* ]] || false
    [ ! -d "$TIMELAPSE_DIR/ok/frames" ]
}

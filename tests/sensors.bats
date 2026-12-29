#!/usr/bin/env bats
# Tests for the sensors API: the real server.py with stub termux-* commands.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    command -v curl >/dev/null || skip "curl needed"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    printf '#!/bin/sh\necho "{\\"percentage\\": 87, \\"temperature\\": 31.5}"\n' > "$B/termux-battery-status"
    for c in termux-torch termux-tts-speak termux-sms-send termux-vibrate termux-notification; do
        printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$B/$c"
    done
    # camera: writes a fake JPEG to the path given last
    printf '#!/bin/sh\nfor a; do f="$a"; done\nprintf "\\377\\330JPEGDATA" > "$f"\n' > "$B/termux-camera-photo"
    chmod +x "$B/"*
    export PATH="$B:$PATH" TX_SENSORS_LOCAL=1
    export SENSORS_TOKEN_FILE="$BATS_TEST_TMPDIR/token" SENSORS_BIND=127.0.0.1
    echo "s3cret-token" > "$SENSORS_TOKEN_FILE"
    export SENSORS_PORT; SENSORS_PORT=$(with_lib "free_port 18800")
}

start_server() {   # $1 = SENSORS_ALLOW
    SENSORS_ALLOW="$1" STATE_DIR="$BATS_TEST_TMPDIR/state" python3 "$ROOT/scripts/sensors/server.py" 2>"$BATS_TEST_TMPDIR/server.log" 3>&- &
    SERVER_PID=$!
    for _ in $(seq 1 30); do curl -fs "http://127.0.0.1:$SENSORS_PORT/health" >/dev/null && return 0; sleep 0.2; done
    cat "$BATS_TEST_TMPDIR/server.log"; return 1
}
teardown() { [ -n "${UP_PID:-}" ] && kill "$UP_PID" 2>/dev/null; [ -n "${SERVER_PID:-}" ] && { kill "$SERVER_PID"; wait "$SERVER_PID"; } 2>/dev/null; true; }
api() { curl -s -o "$BATS_TEST_TMPDIR/body" -w '%{http_code}' "$@"; }

@test "sensors: health is open, everything else needs the right token" {
    start_server "battery"
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/health")" = 200 ]
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/battery")" = 401 ]
    [ "$(api -H 'Authorization: Bearer wrong' "http://127.0.0.1:$SENSORS_PORT/battery")" = 401 ]
    [ "$(api -H 'Authorization: Bearer s3cret-token' "http://127.0.0.1:$SENSORS_PORT/battery")" = 200 ]
    grep -q '"percentage": 87' "$BATS_TEST_TMPDIR/body"
}

@test "sensors call: reads and actions go to the right Termux:API command" {
    start_server "battery torch say photo"
    run "$ROOT/tx" sensors call battery
    [[ "$output" == *'"temperature": 31.5'* ]] || false
    "$ROOT/tx" sensors call torch on=true >/dev/null
    "$ROOT/tx" sensors call say text="build done" >/dev/null
    grep -qx 'termux-torch on' "$CALLS"
    grep -qx 'termux-tts-speak build done' "$CALLS"
    "$ROOT/tx" sensors call photo camera=1 > "$BATS_TEST_TMPDIR/pic.jpg" || true
    LC_ALL=C grep -aq JPEGDATA "$BATS_TEST_TMPDIR/pic.jpg" || {
        echo "--- response:"; cat "$BATS_TEST_TMPDIR/pic.jpg"; echo "--- server log:"; cat "$BATS_TEST_TMPDIR/server.log"; false; }
}

@test "sensors: SMS is off unless allowed, and inputs are checked" {
    start_server "battery vibrate"
    run "$ROOT/tx" sensors call sms/send to=+15551234567 text=hi
    [[ "$output" == *"disabled"*"sms_send"* ]] || false
    run "$ROOT/tx" sensors call vibrate ms=99999
    [[ "$output" == *"between 1 and 5000"* ]] || false
    run "$ROOT/tx" sensors call nope
    [[ "$output" == *"no endpoint"* ]] || false
    [ ! -f "$CALLS" ]
}

@test "sensors: with sms_send allowed, sends to a valid number only" {
    start_server "sms_send"
    run "$ROOT/tx" sensors call sms/send to="not a number" text=hi
    [[ "$output" == *"phone number"* ]] || false
    "$ROOT/tx" sensors call sms/send to=+15551234567 text="hello there" >/dev/null
    grep -qx 'termux-sms-send -n +15551234567 hello there' "$CALLS"
}

@test "sensors: rotating the token locks out the old one" {
    start_server "battery"
    echo "new-token" > "$SENSORS_TOKEN_FILE"
    [ "$(api -H 'Authorization: Bearer s3cret-token' "http://127.0.0.1:$SENSORS_PORT/battery")" = 401 ]
    [ "$(api -H 'Authorization: Bearer new-token' "http://127.0.0.1:$SENSORS_PORT/battery")" = 200 ]
}

@test "sensors: /stream relays the camera video, only with the token" {
    upstream_port=$(with_lib "free_port 18960")
    mkdir -p "$BATS_TEST_TMPDIR/cam"; echo "MJPEGFRAMES" > "$BATS_TEST_TMPDIR/cam/video"
    (cd "$BATS_TEST_TMPDIR/cam" && exec python3 -m http.server "$upstream_port" --bind 127.0.0.1 >/dev/null 2>&1) 3>&- &
    UP_PID=$!
    for _ in $(seq 1 20); do with_lib "port_in_use $upstream_port" && break; sleep 0.2; done
    SENSORS_STREAM_URL="http://127.0.0.1:$upstream_port/video" start_server "stream battery"
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/stream")" = 401 ]
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/stream?token=s3cret-token")" = 200 ]
    grep -q MJPEGFRAMES "$BATS_TEST_TMPDIR/body"
    # ?token= also works for other GETs (browsers), and isn't written to the log
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/battery?token=s3cret-token")" = 200 ]
    ! grep -q s3cret "$BATS_TEST_TMPDIR/server.log"
    kill "$UP_PID"; wait "$UP_PID" 2>/dev/null || true
    [ "$(api "http://127.0.0.1:$SENSORS_PORT/stream?token=s3cret-token")" = 502 ]
    grep -q "IP Webcam" "$BATS_TEST_TMPDIR/body"
}

@test "sensors: camera page opens without a token but holds no data" {
    start_server "photo"
    [ "$(api -D "$BATS_TEST_TMPDIR/headers" "http://127.0.0.1:$SENSORS_PORT/camera")" = 200 ]
    grep -qi 'content-type: text/html' "$BATS_TEST_TMPDIR/headers"
    grep -qi "content-security-policy: default-src 'none'" "$BATS_TEST_TMPDIR/headers"
    grep -q 'API token' "$BATS_TEST_TMPDIR/body"
    ! grep -q s3cret "$BATS_TEST_TMPDIR/body"
}

@test "sensors: motion photos are listed newest first, only by valid name" {
    export MOTION_DIR="$BATS_TEST_TMPDIR/motion"
    mkdir -p "$MOTION_DIR/2026-01-01" "$MOTION_DIR/2026-01-02"
    echo OLD > "$MOTION_DIR/2026-01-01/235959.jpg"
    echo NEW > "$MOTION_DIR/2026-01-02/080000.jpg"
    echo x > "$MOTION_DIR/2026-01-02/notes.txt"
    start_server "motion"
    auth='Authorization: Bearer s3cret-token'; base="http://127.0.0.1:$SENSORS_PORT"
    [ "$(api "$base/motion")" = 401 ]
    [ "$(api "$base/motion/photo?name=2026-01-02/080000.jpg")" = 401 ]
    run "$ROOT/tx" sensors call motion
    [ "$(echo "$output" | grep -o '2026[^"]*' | tr '\n' ' ')" = "2026-01-02/080000.jpg 2026-01-01/235959.jpg " ]
    run "$ROOT/tx" sensors call motion limit=1
    [[ "$output" != *"235959"* ]] || false
    [ "$(api -H "$auth" "$base/motion/photo?name=2026-01-02/080000.jpg")" = 200 ]
    grep -qx NEW "$BATS_TEST_TMPDIR/body"
    [ "$(api -H "$auth" "$base/motion/photo?name=2026-01-02/../../token")" = 400 ]
    [ "$(api -H "$auth" "$base/motion/photo?name=../token")" = 400 ]
    [ "$(api -H "$auth" "$base/motion/photo?name=2026-01-02/111111.jpg")" = 404 ]
    # clips: listed only for photos that have one, same checks
    [[ "$output" == *'"clips": []'* ]] || false
    echo CLIP > "$MOTION_DIR/2026-01-01/235959.mp4"
    run "$ROOT/tx" sensors call motion
    [[ "$output" == *'2026-01-01/235959.mp4'* ]] || false
    [[ "$output" != *'080000.mp4'* ]] || false
    [ "$(api "$base/motion/clip?name=2026-01-01/235959.mp4")" = 401 ]
    [ "$(api -H "$auth" "$base/motion/clip?name=2026-01-01/235959.mp4")" = 200 ]
    grep -qx CLIP "$BATS_TEST_TMPDIR/body"
    [ "$(api -H "$auth" "$base/motion/clip?name=../token")" = 400 ]
}

@test "sensors: motion photos need the motion permission; no folder means an empty list" {
    export MOTION_DIR="$BATS_TEST_TMPDIR/none"
    start_server "motion"
    run "$ROOT/tx" sensors call motion
    [[ "$output" == *'"photos": []'* ]] || false
    kill "$SERVER_PID"; wait "$SERVER_PID" 2>/dev/null || true
    start_server "photo"
    run "$ROOT/tx" sensors call motion
    [[ "$output" == *"disabled"*"motion"* ]] || false
}

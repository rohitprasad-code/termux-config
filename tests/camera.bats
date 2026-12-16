#!/usr/bin/env bats
# Tests for `tx camera` with fake adb and scrcpy that record what they're asked.

load helpers

setup() {
    isolate
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B"
    export LOG="$BATS_TEST_TMPDIR/scrcpy-args" SDK=34 SCRCPY_VER=2.7
    cat > "$B/adb" <<'EOF'
#!/usr/bin/env bash
[ "$1" = devices ] && { echo "List of devices attached"; printf 'fake:5555\tdevice\n'; exit 0; }
[ "$1" = -s ] && shift 2
[ "$1" = shell ] || exit 0
case "$3" in
  ro.build.version.sdk) echo "$SDK" ;;
  ro.product.model) echo Pixel ;;
  ro.build.version.release) echo 14 ;;
esac
EOF
    cat > "$B/scrcpy" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --version ] && { echo "scrcpy $SCRCPY_VER <https://github.com/Genymobile/scrcpy>"; exit 0; }
printf '%s\n' "$@" > "$LOG"
EOF
    chmod +x "$B/"*
    export PATH="$B:$PATH"
}

@test "camera: back camera by default, no audio, on the found device" {
    run "$ROOT/tx" camera
    [ "$status" -eq 0 ]
    grep -qx -- '-s' "$LOG"; grep -qx 'fake:5555' "$LOG"
    grep -qx -- '--video-source=camera' "$LOG"
    grep -qx -- '--camera-facing=back' "$LOG"
    grep -qx -- '--no-audio' "$LOG"
    ! grep -q -- '--record' "$LOG"
}

@test "camera: front, record without a window, size, fps, extra options" {
    "$ROOT/tx" camera front --record "$BATS_TEST_TMPDIR/c.mp4" --no-view --size 1280 --fps 30 -- --orientation=90 >/dev/null
    grep -qx -- '--camera-facing=front' "$LOG"
    grep -qx -- "--record=$BATS_TEST_TMPDIR/c.mp4" "$LOG"
    grep -qx -- '--no-window' "$LOG"
    grep -qx -- '--max-size=1280' "$LOG"
    grep -qx -- '--camera-fps=30' "$LOG"
    grep -qx -- '--orientation=90' "$LOG"
}

@test "camera: --list asks scrcpy for the camera sizes" {
    "$ROOT/tx" camera --list >/dev/null
    grep -qx -- '--list-camera-sizes' "$LOG"
}

@test "camera: refuses old Android, old scrcpy and bad options before starting" {
    SDK=30 run "$ROOT/tx" camera
    [ "$status" -ne 0 ]; [[ "$output" == *"Android 12"* ]] || false
    SCRCPY_VER=2.1 run "$ROOT/tx" camera
    [ "$status" -ne 0 ]; [[ "$output" == *"brew upgrade scrcpy"* ]] || false
    run "$ROOT/tx" camera --no-view
    [ "$status" -ne 0 ]
    run "$ROOT/tx" camera --record clip.avi
    [ "$status" -ne 0 ]
    run "$ROOT/tx" camera sideways
    [ "$status" -ne 0 ]
    [ ! -f "$LOG" ]
}

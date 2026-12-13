#!/usr/bin/env bats
# Tests for `tx headless` with a fake adb that keeps the phone's settings in files.

load helpers

setup() {
    isolate
    P="$BATS_TEST_TMPDIR/phone"; mkdir -p "$P/settings" "$BATS_TEST_TMPDIR/bin"
    export P
    echo 1 > "$P/settings/global.window_animation_scale"     # the phone's original value
    cat > "$BATS_TEST_TMPDIR/bin/adb" <<'EOF'
#!/usr/bin/env bash
echo "adb $*" >> "$P/calls"
[ "$1" = devices ] && { echo "List of devices attached"; [ -f "$P/offline" ] || printf 'fake:5555\tdevice\n'; exit 0; }
[ "$1" = mdns ] && exit 0
[ "$1" = -s ] && shift 2
[ "$1" = shell ] || exit 0
shift
case "$1 $2" in
  "getprop ro.build.version.sdk") echo 34 ;;
  "getprop ro.product.model") echo Pixel ;;
  "getprop ro.build.version.release") echo 14 ;;
  "settings get") [ "$3" = secure ] && [ "$4" = android_id ] && { echo abc123; exit; }
                  cat "$P/settings/$3.$4" 2>/dev/null || echo null ;;
  "settings put") echo "$5" > "$P/settings/$3.$4" ;;
  "settings delete") rm -f "$P/settings/$3.$4" ;;
  "device_config get") cat "$P/settings/dc.$4" 2>/dev/null || echo null ;;
  "device_config put") echo "$5" > "$P/settings/dc.$4" ;;
  "device_config delete") rm -f "$P/settings/dc.$4" ;;
  "pm path") echo "package:/data/app/$3/base.apk" ;;
  "dumpsys deviceidle") echo "$4" >> "$P/whitelist" ;;
esac
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/adb"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "headless apply: sets everything and saves the originals" {
    run "$ROOT/tx" headless
    [ "$status" -eq 0 ]
    [ "$(cat "$P/settings/dc.max_phantom_processes")" = 2147483647 ]
    [ "$(cat "$P/settings/global.stay_on_while_plugged_in")" = 7 ]
    [ "$(cat "$P/settings/global.window_animation_scale")" = 0 ]
    grep -q '+com.termux$' "$P/whitelist"
    grep -q '+com.termux.boot' "$P/whitelist"
    prev="$HOME/.config/termux-config/headless-abc123.prev"
    grep -q '^global window_animation_scale 1$' "$prev"
}

@test "headless undo: restores originals and removes what wasn't set before" {
    "$ROOT/tx" headless >/dev/null
    run "$ROOT/tx" headless undo
    [ "$status" -eq 0 ]
    [ "$(cat "$P/settings/global.window_animation_scale")" = 1 ]
    [ ! -f "$P/settings/global.stay_on_while_plugged_in" ]
    [ ! -f "$P/settings/dc.max_phantom_processes" ]
}

@test "headless: re-applying doesn't overwrite the saved originals" {
    "$ROOT/tx" headless >/dev/null
    "$ROOT/tx" headless >/dev/null
    grep -q '^global window_animation_scale 1$' "$HOME/.config/termux-config/headless-abc123.prev"
}

@test "headless: no phone explains how to pair" {
    touch "$P/offline"
    run "$ROOT/tx" headless
    [ "$status" -ne 0 ]
    [[ "$output" == *"tx headless pair"* ]] || false
}

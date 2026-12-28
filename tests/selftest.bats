#!/usr/bin/env bats
# Tests for `tx selftest` with a fake phone: `sv` really runs the services (and
# restarts crashed ones, like runit), and termux-* commands are stubs.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    command -v curl >/dev/null || skip "curl needed"
    export SVDIR="$BATS_TEST_TMPDIR/sv" APPS_DIR="$BATS_TEST_TMPDIR/apps"
    export PREFIX="$BATS_TEST_TMPDIR/prefix" TMPDIR="$BATS_TEST_TMPDIR/tmp"
    export TX_APP_SKIP_BUILD=1 TX_APP_SETTLE=0 TX_SELFTEST_LOCAL=1 APP_PORT_START=18200
    export CALLS="$BATS_TEST_TMPDIR/calls"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$SVDIR" "$TMPDIR" "$B"

    cat > "$B/sv" <<'SV'
#!/usr/bin/env bash
a="$1"; d="$SVDIR/$2"; [ -d "$d" ] || exit 1
alive() { [ -f "$d/.pid" ] && kill -0 "$(cat "$d/.pid")" 2>/dev/null; }
start() { touch "$d/.up"; [ -f "$d/run" ] || return 0; bash "$d/run" >/dev/null 2>&1 3>&- & echo $! > "$d/.pid"; }
stop()  { rm -f "$d/.up"; alive && kill "$(cat "$d/.pid")"; rm -f "$d/.pid"; }
case "$a" in
  status) [ -f "$d/.up" ] && ! alive && [ -z "$NO_RESTART" ] && start
          if alive; then echo "run: $2: (pid $(cat "$d/.pid")) 5s"; else echo "down: $2: 5s"; fi ;;
  up) alive || start ;;
  restart) stop; start ;;
  down) stop ;;
esac
exit 0
SV
    printf '#!/bin/sh\nexec sv up "$1"\n' > "$B/sv-enable"
    printf '#!/bin/sh\nexec sv down "$1"\n' > "$B/sv-disable"
    printf '#!/bin/sh\nexit 0\n' > "$B/pgrep"
    printf '#!/bin/sh\nexec python3 "$@"\n' > "$B/python"
    printf '#!/bin/sh\necho "{\\"percentage\\": 87}"\n' > "$B/termux-battery-status"
    printf '#!/bin/sh\nfor a; do f="$a"; done\nprintf "\\377\\330JPEGDATA" > "$f"\n' > "$B/termux-camera-photo"
    for c in termux-torch termux-notification termux-notification-remove; do
        printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$B/$c"
    done
    chmod +x "$B/"*
    export PATH="$B:$PATH"
}

teardown() {
    local f
    for f in "$BATS_TEST_TMPDIR"/sv/*/.pid; do [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; done
    true
}

nothing_left() {
    [ ! -d "$APPS_DIR/tx-selftest" ]
    [ ! -d "$SVDIR/tx-app-tx-selftest" ]
    [ -z "$(ls -A "$TMPDIR")" ]
    [ ! -d "$STATE_DIR/selftest.lock" ]
}

@test "selftest: runs a real app, crashes it, uses the hardware and cleans up" {
    # A fake JPEG can't be compared, so hide Pillow: that check is skipped
    printf '#!/bin/sh\n[ "$2" = "import PIL" ] && exit 1\nexec python3 "$@"\n' > "$B/python"
    run "$ROOT/tx" selftest
    echo "$output"
    [[ "$output" == *"✓ deployed a test app"* ]] || false
    [[ "$output" == *"✓ restarted by itself after a crash"* ]] || false
    [[ "$output" == *"✓ status page builds"* ]] || false
    [[ "$output" == *"✓ removed the test app"* ]] || false
    [[ "$output" == *"✓ sensors API: battery"* ]] || false
    [[ "$output" == *"✓ sensors API: rejects a wrong token"* ]] || false
    [[ "$output" == *"✓ camera takes a photo"* ]] || false
    [[ "$output" == *"✓ torch on and off"* ]] || false
    [ "$(grep '^termux-torch' "$CALLS" | tail -1)" = "termux-torch off" ]
    grep -q 'termux-notification-remove tx-selftest' "$CALLS"
    nothing_left
}

@test "selftest: a service that doesn't restart after a crash fails" {
    export NO_RESTART=1
    run "$ROOT/tx" selftest
    [ "$status" -eq 1 ]
    [[ "$output" == *"✗ didn't come back after a crash"* ]] || false
    nothing_left
}

@test "selftest: a camera that gives no image fails with the reason" {
    printf '#!/bin/sh\nexit 0\n' > "$B/termux-camera-photo"
    run "$ROOT/tx" selftest
    [ "$status" -eq 1 ]
    [[ "$output" == *"✗ camera (HTTP"* ]] || false
    [[ "$output" == *"no image"* ]] || false
    nothing_left
}

@test "selftest --quick: checks services only and names the ones that are down" {
    mkdir -p "$SVDIR/broken"; echo 'exit 1' > "$SVDIR/broken/run"
    mkdir -p "$SVDIR/off"; echo 'exit 1' > "$SVDIR/off/run"; touch "$SVDIR/off/down"
    run "$ROOT/tx" selftest --quick
    [ "$status" -eq 1 ]
    [[ "$output" == *"enabled but not running: broken"* ]] || false
    [[ "$output" != *"running: broken off"* ]] || false
    [[ "$output" != *"deployed"* ]] || false
    [ ! -f "$CALLS" ]
    nothing_left
}

@test "selftest: rejects unknown options" {
    run "$ROOT/tx" selftest --nope
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unknown option"* ]] || false
}

@test "selftest --quick: exits 0 when everything works" {
    export SSH_PORT; SSH_PORT=$(with_lib "free_port 18900")
    python3 -m http.server "$SSH_PORT" --bind 127.0.0.1 >/dev/null 2>&1 3>&- &
    srv=$!
    for _ in $(seq 1 30); do curl -fs "http://127.0.0.1:$SSH_PORT/" >/dev/null && break; sleep 0.2; done
    mkdir -p "$STATE_DIR"; echo $$ > "$STATE_DIR/watchdog.pid"
    run "$ROOT/tx" selftest --quick
    kill "$srv"; wait "$srv" 2>/dev/null || true
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"4 passed, 0 failed, 1 skipped"* ]] || false
}

@test "selftest on the Mac: checks SSH and a trial backup, then the phone's tests" {
    command -v rsync >/dev/null || skip "rsync not installed"
    unset TX_SELFTEST_LOCAL
    export TX_TERMUX_FILES="$BATS_TEST_TMPDIR/phone" BACKUP_DEST="$BATS_TEST_TMPDIR/real-backups"
    mkdir -p "$TX_TERMUX_FILES/usr/etc/ssh" "$BATS_TEST_TMPDIR/phone-tmp"
    echo "Port 8022" > "$TX_TERMUX_FILES/usr/etc/ssh/sshd_config"
    # Fake ssh: run the command locally as "the phone", with its own state folder
    cat > "$B/ssh" <<'SSH'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in -o|-p|-i|-l) shift 2 ;; -*) shift ;; *) break ;; esac; done
shift
export TX_SELFTEST_LOCAL=1 STATE_DIR="$BATS_TEST_TMPDIR/phone-state" TMPDIR="$BATS_TEST_TMPDIR/phone-tmp"
exec bash -c "$*"
SSH
    printf '#!/bin/sh\nexec "%s/tx" "$@"\n' "$ROOT" > "$B/tx"
    printf '#!/bin/sh\necho Darwin\n' > "$B/uname"
    chmod +x "$B/"*
    run "$ROOT/tx" selftest
    echo "$output"
    [[ "$output" == *"✓ SSH to 'phone' works"* ]] || false
    [[ "$output" == *"✓ trial backup copied from the phone"* ]] || false
    [[ "$output" == *"Mac: 2 passed, 0 failed"* ]] || false
    [[ "$output" == *"✓ deployed a test app"* ]] || false
    [ "$status" -eq 1 ]                          # the fake phone has no sshd, and that must show
    [ ! -d "$BACKUP_DEST" ]                      # real snapshots untouched
    nothing_left

    # A phone without this command gets told to update
    printf '#!/bin/sh\necho "old tx"\n' > "$B/tx"
    run "$ROOT/tx" selftest
    [ "$status" -eq 1 ]
    [[ "$output" == *"tx update"* ]] || false
}

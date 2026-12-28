#!/usr/bin/env bash
# Tries the real features end to end and prints pass / fail / skip for each.
# (`tx doctor` checks that things are installed; this checks that they work.)
#
# Usage: tx selftest [--quick]
#   on the phone   services, a throwaway app, status page, sensors API, camera, torch
#   on the Mac     the SSH link and a small trial backup, then the phone's tests over SSH
#   --quick        skip the throwaway app and the hardware (nothing is started)
#
# It cleans up after itself: the test app, photo, token and backup are deleted.
# The torch blinks once and one notification appears briefly.
# Not tested: sending SMS, speech, tunnels, tx headless and tx camera.
# Exit code: 0 if nothing failed, 1 otherwise.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

QUICK=""
for arg in "$@"; do
    case "$arg" in
        --quick) QUICK=1 ;;
        -h|--help|help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "Unknown option: $arg. Usage: tx selftest [--quick]" ;;
    esac
done

TX="$TX_ROOT/tx"
APP=tx-selftest          # reserved name for the throwaway app
PASSED=0; FAILED=0; SKIPPED=0
WORK=""; SERVER_PID=""; APP_MADE=""; TORCH_ON=""

pass() { ok "$1"; PASSED=$((PASSED + 1)); }
fail() { echo "  ${C_R}✗${C_N} $1"; [ -n "${2:-}" ] && echo "      $2"; FAILED=$((FAILED + 1)); }
skip() { echo "  ${C_Y}-${C_N} $1 (skipped: $2)"; SKIPPED=$((SKIPPED + 1)); }

# Termux:API commands hang when the app is missing, so never wait forever.
limit() { local s="$1"; shift; if has timeout; then timeout "$s" "$@"; else "$@"; fi; }
last_line() { grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -n 1 | sed 's/^[[:space:]]*//' | cut -c1-160; }

remove_app() {
    "$TX" app rm "$APP" --purge >/dev/null 2>&1
    rm -rf "${PREFIX:-}/var/log/sv/tx-app-$APP"
    rm -f "$(health_file "$APP")" "${UPTIME_DIR:-$HOME/.local/share/termux-config/uptime}/$APP.log"
}

# shellcheck disable=SC2329  # called from the trap
cleanup() {
    trap - EXIT INT TERM
    [ -n "$TORCH_ON" ] && limit 10 termux-torch off >/dev/null 2>&1
    [ -n "$SERVER_PID" ] && { kill "$SERVER_PID"; wait "$SERVER_PID"; } 2>/dev/null
    [ -n "$APP_MADE" ] && remove_app
    [ -n "$WORK" ] && rm -rf "$WORK"
    rm -rf "$STATE_DIR/selftest.lock"
}

begin() {
    acquire_lock selftest
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/tx-selftest.XXXXXX") || die "Could not create a temp folder"
    trap cleanup EXIT
    trap 'cleanup; exit 130' INT TERM
}

summary() {
    echo
    info "$1: $PASSED passed, $FAILED failed, $SKIPPED skipped"
    [ "$FAILED" -eq 0 ]
}

# ---------------------------------------------------------------- phone tests
test_services() {
    info "Services"
    if port_in_use "$SSH_PORT"; then pass "sshd answers on port $SSH_PORT"
    else fail "sshd isn't answering on port $SSH_PORT" "tx server setup"; fi

    if ! services_available; then fail "service manager missing" "tx server setup"; return; fi
    if pgrep -f runsvdir >/dev/null; then pass "service manager running"
    else fail "service manager not running" "restart Termux, or: tx watchdog check"; fi

    local d s down=""
    for d in "$SVDIR"/*/; do
        s=$(basename "$d")
        [ -f "$d/run" ] && [ ! -f "$d/down" ] && [ "$s" != "tx-app-$APP" ] || continue
        case "$(sv status "$s" 2>/dev/null)" in run:*) ;; *) down="$down $s" ;; esac
    done
    if [ -z "$down" ]; then pass "every enabled service is running"
    else fail "enabled but not running:$down" "sv status <name>; logs: ${PREFIX:-}/var/log/sv/<name>/current"; fi

    if "$TX" watchdog status 2>/dev/null | grep -q 'Watchdog running'; then pass "watchdog running"
    else fail "watchdog not running" "tx watchdog start"; fi
}

svc_pid() { sv status "tx-app-$APP" 2>/dev/null | sed -n 's/^run:[^(]*(pid \([0-9]*\)).*/\1/p'; }

# Waits up to $1 seconds for the test app to serve its page.
app_answers() {
    local i
    for ((i = 0; i < $1; i++)); do
        curl -fsS -m 3 "http://127.0.0.1:$PORT/" 2>/dev/null | grep -q "$MARK" && return 0
        sleep 1
    done
    return 1
}

test_app() {
    info "Apps"
    if ! services_available; then skip "test app" "no service manager"; return; fi
    if ! has python; then skip "test app" "needs python: pkg install python"; return; fi
    if ! has curl;   then skip "test app" "needs curl: pkg install curl"; return; fi
    if [ -d "$APPS_DIR/$APP" ]; then remove_app; fi     # left over from an interrupted run

    MARK="selftest-$$-$(date +%s)"
    mkdir -p "$WORK/app"; echo "$MARK" > "$WORK/app/index.html"
    APP_MADE=1
    # shellcheck disable=SC2016  # $PORT is expanded by the service
    if ! "$TX" app deploy "$WORK/app" "$APP" --cmd 'exec python -m http.server $PORT --bind 127.0.0.1' >"$WORK/out" 2>&1; then
        fail "deploy a test app" "$(last_line "$WORK/out")"; return
    fi
    PORT=$(sed -n 's/^PORT=//p' "$APPS_DIR/$APP/.tx-app")
    if app_answers 15; then pass "deployed a test app; it answers on port $PORT"
    else fail "test app deployed but doesn't answer on port $PORT" "$("$TX" app logs "$APP" 2>&1 | tail -n 1)"; return; fi

    # Crash it on purpose: the service manager must bring it back
    local old new="" i; old=$(svc_pid)
    if [ "${old:-0}" -gt 1 ] && kill -9 "$old" 2>/dev/null; then
        for ((i = 0; i < 15; i++)); do
            new=$(svc_pid); [ -n "$new" ] && [ "$new" != "$old" ] && break
            sleep 1
        done
        if [ -n "$new" ] && [ "$new" != "$old" ] && app_answers 15; then pass "restarted by itself after a crash"
        else fail "didn't come back after a crash" "sv status tx-app-$APP"; fi
    else fail "couldn't find the test app's process to crash it" "sv status tx-app-$APP"; fi

    # Status page, built into the temp folder from one fake check
    mkdir -p "$WORK/uptime" "$WORK/page"; echo "$(date +%s) up" > "$WORK/uptime/$APP.log"
    if UPTIME_DIR="$WORK/uptime" APPS_DIR="$APPS_DIR" STATUS_APP="$STATUS_APP" STATUS_TITLE="$STATUS_TITLE" \
       STATUS_DAYS="$STATUS_DAYS" STATUS_APPS="$APP" WATCHDOG_INTERVAL="$WATCHDOG_INTERVAL" \
       python "$TX_ROOT/scripts/status/build.py" "$WORK/page/index.html" >"$WORK/out" 2>&1 \
       && grep -q "$APP" "$WORK/page/index.html"; then pass "status page builds"
    else fail "status page didn't build" "$(last_line "$WORK/out")"; fi

    remove_app
    if [ ! -d "$APPS_DIR/$APP" ] && [ ! -d "$SVDIR/tx-app-$APP" ]; then APP_MADE=""; pass "removed the test app"
    else fail "test app wasn't fully removed" "tx app rm $APP --purge"; fi
}

# Calls the test copy of the sensors API; saves the body, prints the HTTP status.
api() {
    local path="$1"; shift
    curl -s -m 60 -o "$WORK/body" -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$@" "http://127.0.0.1:$API_PORT$path"
}
api_error() { head -c 160 "$WORK/body" 2>/dev/null | tr -d '\n'; }

test_hardware() {
    info "Hardware (Termux:API)"
    if ! has termux-battery-status; then skip "hardware" "needs termux-api: pkg install termux-api"; return; fi
    if ! has python; then skip "hardware" "needs python: pkg install python"; return; fi
    if ! has curl;   then skip "hardware" "needs curl: pkg install curl"; return; fi
    if ! limit 15 termux-battery-status 2>/dev/null | grep -q percentage; then
        fail "Termux:API app isn't responding" "install the Termux:API app (same source as Termux) and open it once"
        return
    fi
    pass "Termux:API app responds"

    # A private copy of the API on its own port, so this works whether or not
    # `tx sensors` is set up, and never touches the real token.
    TOKEN="selftest-$RANDOM$RANDOM$RANDOM"
    ( umask 077; printf '%s' "$TOKEN" > "$WORK/token" )
    API_PORT=$(free_port 18765) || { fail "no free port for the sensors API"; return; }
    SENSORS_TOKEN_FILE="$WORK/token" SENSORS_PORT="$API_PORT" SENSORS_BIND=127.0.0.1 \
    SENSORS_ALLOW="battery photo torch notify" STATE_DIR="$STATE_DIR" \
        python "$TX_ROOT/scripts/sensors/server.py" >"$WORK/server.log" 2>&1 3>&- &
    SERVER_PID=$!
    local up="" code
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -fsS -m 2 "http://127.0.0.1:$API_PORT/health" >/dev/null 2>&1 && { up=1; break; }
        sleep 1
    done
    if [ -z "$up" ]; then fail "sensors API didn't start" "$(last_line "$WORK/server.log")"; return; fi

    code=$(api /battery)
    if [ "$code" = 200 ]; then pass "sensors API: battery"
    else fail "sensors API: battery (HTTP $code)" "$(api_error)"; fi
    code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer wrong" "http://127.0.0.1:$API_PORT/battery")
    if [ "$code" = 401 ]; then pass "sensors API: rejects a wrong token"
    else fail "sensors API: a wrong token got HTTP $code instead of 401"; fi

    code=$(api /photo)
    if [ "$code" = 200 ] && [ "$(od -An -tx1 -N2 "$WORK/body" | tr -d ' \n')" = ffd8 ]; then
        pass "camera takes a photo"
        cp "$WORK/body" "$WORK/photo.jpg"
        if python -c 'import PIL' 2>/dev/null; then
            if PYTHONPATH="$TX_ROOT/scripts/camera" python -c \
                'import sys, camlib; sys.exit(camlib.difference(sys.argv[1], sys.argv[1]) != 0)' "$WORK/photo.jpg" 2>"$WORK/out"
            then pass "motion alerts can compare photos"
            else fail "motion alerts can't compare photos" "$(last_line "$WORK/out")"; fi
        else skip "motion alerts" "needs python-pillow; tx motion start installs it"; fi
    else fail "camera (HTTP $code)" "$(api_error) Allow Camera for Termux:API in Android settings, and try with the screen on"; fi

    TORCH_ON=1
    code=$(api /torch -X POST -H 'Content-Type: application/json' -d '{"on": true}')
    sleep 1
    if [ "$code" = 200 ] && [ "$(api /torch -X POST -H 'Content-Type: application/json' -d '{"on": false}')" = 200 ]; then
        TORCH_ON=""; pass "torch on and off"
    else fail "torch (HTTP $code)" "$(api_error)"; fi

    if limit 15 termux-notification --id tx-selftest --title "termux-config" --content "Self-test" >/dev/null 2>&1; then
        pass "notification sent"
        limit 15 termux-notification-remove tx-selftest >/dev/null 2>&1
    else fail "notification" "allow notifications for Termux:API in Android settings"; fi

    kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""

    # The real service, if the user has turned it on
    if [ -d "$SVDIR/tx-sensors" ] && [ ! -f "$SVDIR/tx-sensors/down" ]; then
        if curl -fsS -m 5 "http://127.0.0.1:$SENSORS_PORT/health" >/dev/null 2>&1; then pass "tx sensors answers on port $SENSORS_PORT"
        else fail "tx sensors is on but not answering on port $SENSORS_PORT" "tx sensors restart"; fi
    else skip "tx sensors service" "not turned on: tx sensors start"; fi
}

phone_tests() {
    begin
    test_services
    if [ -n "$QUICK" ]; then skip "test app and hardware" "--quick"
    else test_app; test_hardware; fi
    summary "Phone"
}

# ---------------------------------------------------------------- Mac tests
mac_tests() {
    require_mac
    begin
    info "Mac to phone"
    phone_reach
    pass "SSH to '$PHONE_HOST' works without a password"

    if ! phone_run 'tx help' 2>/dev/null | grep -q '^  selftest'; then
        fail "the phone's tx is older than this one" "on the phone: tx update"
        summary "Mac"; return
    fi

    if [ -n "$QUICK" ]; then skip "trial backup" "--quick"
    # One small file into a temp folder, so real snapshots aren't touched
    elif BACKUP_DEST="$WORK/backup" BACKUP_PATHS="usr/etc/ssh/sshd_config" "$TX" backup now >"$WORK/out" 2>&1 \
         && [ -s "$WORK/backup/latest/usr/etc/ssh/sshd_config" ]; then pass "trial backup copied from the phone"
    else fail "trial backup" "$(last_line "$WORK/out")"; fi

    local mac_ok=0 phone_ok=0
    summary "Mac" || mac_ok=1
    echo
    info "Running the phone's tests over SSH"
    phone_run "tx selftest${QUICK:+ --quick}" || phone_ok=1
    [ "$mac_ok" = 0 ] && [ "$phone_ok" = 0 ]
}

# TX_SELFTEST_LOCAL runs the phone's tests on this machine (used by the bats tests)
if is_termux || [ -n "${TX_SELFTEST_LOCAL:-}" ]; then phone_tests; else mac_tests; fi

#!/usr/bin/env bash
# Keeps the phone's server alive. Every WATCHDOG_INTERVAL seconds it:
#   - restarts the service manager (runsvdir) if Android killed it
#   - brings back any enabled service that isn't running (sshd, tunnels, tx apps...)
#   - health-checks each app (port, or HTTP path) and restarts ones that stop responding
#   - restarts sshd if its port stops answering
#   - re-takes the wake lock
#   - sends a phone notification when the battery is hot or storage is nearly full
# It runs outside runit on purpose, so it can repair runit itself.
#
# Usage: tx watchdog start|stop|status|check|log
#   start   run in the background (also started on boot by `tx server setup`)
#   check   run one round now and print what it did

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

LOG="${WATCHDOG_LOG:-$HOME/.local/share/termux-config/watchdog.log}"
PIDFILE="$STATE_DIR/watchdog.pid"
mkdir -p "$(dirname "$LOG")"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG"; }

notify() {
    has termux-notification || return 0
    termux-notification --id "tx-watchdog-$1" --title "termux-config" --content "$2" >/dev/null 2>&1 || true
}

trim_log() {
    [ -f "$LOG" ] || return 0
    [ "$(wc -l < "$LOG")" -gt 1000 ] || return 0
    tail -n 500 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
}

start_runsvdir() {
    if has service-daemon; then service-daemon start >/dev/null 2>&1
    elif [ -f "${PREFIX:-}/etc/profile.d/start-services.sh" ]; then
        # shellcheck disable=SC1091
        . "$PREFIX/etc/profile.d/start-services.sh"
    fi
}

# One round of checks. Prints a line for each repair; silent when all is well.
check() {
    local fixed=0 d svc st

    if has sv && [ -n "${SVDIR:-}" ] && [ -d "$SVDIR" ] && ! pgrep -f runsvdir >/dev/null 2>&1; then
        log "runsvdir was not running; starting it"
        start_runsvdir; sleep 3; fixed=1
    fi

    if services_available; then
        for d in "$SVDIR"/*/; do
            [ -d "$d" ] || continue
            svc=$(basename "$d")
            [ -f "$d/down" ] && continue          # disabled on purpose
            st=$(sv status "$svc" 2>/dev/null | cut -d: -f1)
            [ "$st" = "run" ] && continue
            log "$svc was ${st:-unknown}; starting it"
            sv up "$svc" >/dev/null 2>&1 || true
            fixed=1
        done
    fi

    check_apps
    build_status_page

    # sshd can be "running" yet not listening (e.g. after a network change)
    if pgrep -x sshd >/dev/null 2>&1 && ! port_in_use "$SSH_PORT"; then
        log "sshd not answering on port $SSH_PORT; restarting it"
        restart_sshd; fixed=1
    fi

    has termux-wake-lock && termux-wake-lock >/dev/null 2>&1

    if has termux-battery-status; then
        local temp
        temp=$(termux-battery-status 2>/dev/null | sed -n 's/.*"temperature": *\([0-9]*\).*/\1/p')
        if [ -n "$temp" ] && [ "$temp" -ge "$BATTERY_WARN_TEMP" ]; then
            log "battery at ${temp}°C (limit $BATTERY_WARN_TEMP)"
            notify battery "Battery is ${temp}°C. Unplug or cool the phone."
        fi
    fi

    local used
    used=$(df -P "$HOME" 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')
    if [ -n "$used" ] && [ "$used" -ge 95 ]; then
        log "storage ${used}% full"
        notify storage "Storage is ${used}% full."
    fi

    [ "$fixed" = 1 ] && notify repaired "Watchdog restarted something. See: tx watchdog log"
    trim_log
    return 0
}

# Uptime history for the status page: one "epoch up|down" line per check,
# trimmed to STATUS_DAYS.
UPTIME_DIR="${UPTIME_DIR:-$HOME/.local/share/termux-config/uptime}"
record() {
    local f="$UPTIME_DIR/$1.log" max=$(( STATUS_DAYS * 86400 / WATCHDOG_INTERVAL + 100 ))
    mkdir -p "$UPTIME_DIR"
    echo "$(date +%s) $2" >> "$f"
    if [ "$(wc -l < "$f")" -gt $((max + 500)) ]; then tail -n "$max" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; fi
}

# Rebuilds the public status page after each round, if it's turned on.
build_status_page() {
    [ -f "$APPS_DIR/$STATUS_APP/.tx-app" ] || return 0
    local py out="$APPS_DIR/$STATUS_APP/public/index.html"
    py=$(command -v python || command -v python3) || return 0
    UPTIME_DIR="$UPTIME_DIR" APPS_DIR="$APPS_DIR" STATUS_APP="$STATUS_APP" STATUS_TITLE="$STATUS_TITLE" \
    STATUS_DAYS="$STATUS_DAYS" STATUS_APPS="$STATUS_APPS" WATCHDOG_INTERVAL="$WATCHDOG_INTERVAL" \
        "$py" "$TX_ROOT/scripts/status/build.py" "$out" >/dev/null 2>&1 \
        || log "status page build failed (tx status-page build)"
}

# Apps can be "running" yet hung or not listening. Probe each one; restart it
# after HEALTH_FAILS failures in a row. Apps that just started get HEALTH_GRACE.
check_apps() {
    services_available || return 0
    local m name port path line st secs hf fails
    mkdir -p "$STATE_DIR/health"
    for m in "$APPS_DIR"/*/.tx-app; do
        [ -f "$m" ] || continue
        name=$(basename "$(dirname "$m")")
        port=$(sed -n 's/^PORT=//p' "$m"); path=$(sed -n 's/^HEALTH=//p' "$m")
        hf=$(health_file "$name")
        line=$(sv status "tx-app-$name" 2>/dev/null); st=${line%%:*}
        if [ "$st" != run ]; then                      # restarting is handled above
            [ -f "$SVDIR/tx-app-$name/down" ] || record "$name" down
            continue
        fi
        if [ "$path" = off ]; then                     # not checked: running counts as up
            rm -f "$hf"; record "$name" up
            continue
        fi
        secs=$(echo "$line" | sed -n 's/.*) \([0-9]*\)s.*/\1/p')
        [ "${secs:-0}" -lt "$HEALTH_GRACE" ] && continue

        if app_probe "$port" "$path"; then
            echo ok > "$hf"; record "$name" up; continue
        fi
        record "$name" down
        fails=$(sed -n 's/^failing \([0-9]*\).*/\1/p' "$hf" 2>/dev/null)
        fails=$(( ${fails:-0} + 1 ))
        if [ "$fails" -ge "$HEALTH_FAILS" ]; then
            log "$name failed its health check ${path:-port $port} $fails times; restarting it"
            sv restart "tx-app-$name" >/dev/null 2>&1 || true
            echo restarted > "$hf"
            notify "app-$name" "$name stopped responding and was restarted."
            fixed=1
        else
            log "$name health check failed (${path:-port $port}) $fails/$HEALTH_FAILS"
            echo "failing $fails/$HEALTH_FAILS" > "$hf"
        fi
    done
}

running_pid() {
    local pid
    pid=$(cat "$PIDFILE" 2>/dev/null) || return 1
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && echo "$pid"
}

loop() {
    echo $$ > "$PIDFILE"
    trap 'rm -f "$PIDFILE"; exit 0' TERM INT
    log "watchdog started (every ${WATCHDOG_INTERVAL}s)"
    while true; do
        check >/dev/null
        sleep "$WATCHDOG_INTERVAL" & wait $!
    done
}

case "${1:-status}" in
    start)
        if pid=$(running_pid); then ok "Watchdog already running (pid $pid)"; exit 0; fi
        nohup bash "$0" _loop >/dev/null 2>&1 &
        sleep 1
        if pid=$(running_pid); then ok "Watchdog running (pid $pid), checks every ${WATCHDOG_INTERVAL}s"
        else die "Watchdog didn't start. Try: tx watchdog check"; fi ;;
    stop)
        if pid=$(running_pid); then kill "$pid"; rm -f "$PIDFILE"; ok "Watchdog stopped"
        else ok "Watchdog wasn't running"; fi ;;
    status)
        if pid=$(running_pid); then ok "Watchdog running (pid $pid), every ${WATCHDOG_INTERVAL}s"
        else warn "Watchdog not running. Start: tx watchdog start"; fi
        [ -f "$LOG" ] && { echo "  Recent:"; tail -n 5 "$LOG" | sed 's/^/    /'; } ;;
    check)
        out=$(check)
        if [ -n "$out" ]; then echo "$out"; else ok "All good, nothing to fix"; fi ;;
    log) [ -f "$LOG" ] && tail -n "${2:-50}" "$LOG" || echo "No log yet." ;;
    _loop) loop ;;
    *) die "Usage: tx watchdog start|stop|status|check|log" ;;
esac

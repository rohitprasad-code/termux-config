#!/usr/bin/env bash
# The phone's hardware as an HTTP API (battery, GPS, camera, torch, speech,
# notifications, vibration, SMS) for your apps or the Mac. Runs as a service.
#
# Usage:
#   tx sensors start | stop | restart | status
#   tx sensors token [--rotate]     print the API token (--rotate makes a new one)
#   tx sensors url                  how to call it from the Mac or an app
#   tx sensors call <endpoint> [key=value ...]   e.g.
#       tx sensors call battery
#       tx sensors call photo camera=1 > selfie.jpg
#       tx sensors call say text="build finished"
#       tx sensors call sms/send to=+15551234567 text=hi     (needs sms_send allowed)
#   `call` works on the phone and on the Mac (it goes through ssh).
#
# Every request needs the token. Only SENSORS_ALLOW endpoints are served; reading
# and sending SMS are off until you add sms_read / sms_send there.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

SVC=tx-sensors
TOKEN_FILE="${SENSORS_TOKEN_FILE:-$(dirname "$TX_USER_CONFIG")/sensors.token}"
SERVER="$TX_ROOT/scripts/sensors/server.py"
LOG_DIR="${PREFIX:-}/var/log/sv/$SVC"

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }

make_token() {
    mkdir -p "$(dirname "$TOKEN_FILE")"
    ( umask 077; od -An -tx1 -N24 /dev/urandom | tr -d ' \n' > "$TOKEN_FILE" )
}

write_service() {
    local sd="$SVDIR/$SVC"
    mkdir -p "$sd/log" "$LOG_DIR"
    {
        echo '#!/data/data/com.termux/files/usr/bin/sh'
        echo '# Managed by termux-config (tx sensors)'
        echo 'exec 2>&1'
        printf 'export SENSORS_TOKEN_FILE=%q SENSORS_PORT=%q SENSORS_BIND=%q SENSORS_ALLOW=%q SENSORS_STREAM_URL=%q MOTION_DIR=%q STATE_DIR=%q\n' \
            "$TOKEN_FILE" "$SENSORS_PORT" "$SENSORS_BIND" "$SENSORS_ALLOW" "$SENSORS_STREAM_URL" "$MOTION_DIR" "$STATE_DIR"
        printf 'exec python %q\n' "$SERVER"
    } > "$sd/run"
    printf '#!/data/data/com.termux/files/usr/bin/sh\nexec svlogd -tt %q\n' "$LOG_DIR" > "$sd/log/run"
    chmod 700 "$sd/run"; chmod +x "$sd/log/run"      # run can hold the camera login
}

# Builds a curl call for an endpoint. GET for reads, POST (JSON) for actions.
call_local() {
    local ep="${1:-}"; shift || true
    [ -n "$ep" ] || die "Usage: tx sensors call <endpoint> [key=value ...]   (endpoints: tx sensors call /)"
    [ -f "$TOKEN_FILE" ] || die "No token yet. Run: tx sensors start"
    ep="/${ep#/}"
    local method=POST
    case "$ep" in /|/battery|/location|/photo|/motion|/motion/photo|/motion/clip|/sms|/health) method=GET ;; esac
    has curl || need_pkg curl
    local url="http://127.0.0.1:$SENSORS_PORT$ep" kv
    local args=(-sS -m 90 -H "Authorization: Bearer $(cat "$TOKEN_FILE")")
    if [ "$method" = GET ]; then
        for kv in "$@"; do args+=(--data-urlencode "$kv"); done
        [ $# -gt 0 ] && args+=(-G)
    else
        # key=value pairs -> JSON object (true/false/numbers stay typed)
        local json
        local py; py=$(command -v python || command -v python3) || die "python is needed for tx sensors call"
        json=$("$py" - "$@" <<'EOF'
import json, sys
out = {}
for kv in sys.argv[1:]:
    k, _, v = kv.partition("=")
    if v.lower() in ("true", "false"):
        v = v.lower() == "true"
    elif v.isdigit():
        v = int(v)
    out[k] = v
print(json.dumps(out))
EOF
) || die "python is needed for tx sensors call"
        args+=(-X POST -H "Content-Type: application/json" --data-binary "$json")
    fi
    curl "${args[@]}" "$url"
}

cmd="${1:-status}"; [ $# -gt 0 ] && shift
case "$cmd" in
    start)
        require_termux
        services_available || die "Service manager missing. Run 'tx server setup' first."
        need_pkg python
        need_pkg termux-battery-status termux-api
        [ -s "$TOKEN_FILE" ] || { make_token; ok "Created API token ($TOKEN_FILE)"; }
        port_in_use "$SENSORS_PORT" && [ "$(sv status "$SVC" 2>/dev/null | cut -d: -f1)" != run ] \
            && die "Port $SENSORS_PORT is busy. Set SENSORS_PORT in $TX_USER_CONFIG"
        write_service
        for _ in 1 2 3 4 5 6; do [ -e "$SVDIR/$SVC/supervise" ] && break; sleep 1; done
        sv-enable "$SVC" >/dev/null 2>&1 || sv up "$SVC" >/dev/null 2>&1
        sv restart "$SVC" >/dev/null 2>&1 || true
        sleep 2
        if curl -fsS -m 3 "http://127.0.0.1:$SENSORS_PORT/health" >/dev/null 2>&1; then ok "Sensors API running on port $SENSORS_PORT"
        else warn "Not answering yet. Logs: tail $LOG_DIR/current"; fi
        warn_open_camera
        echo "  Enabled: $SENSORS_ALLOW"
        echo "  Next:    tx sensors url"
        echo "  The Termux:API app must be installed, and Android will ask for camera/location/SMS"
        echo "  permission the first time each is used." ;;
    stop)
        require_termux
        sv-disable "$SVC" >/dev/null 2>&1 || sv down "$SVC" >/dev/null 2>&1 || true
        ok "Sensors API stopped" ;;
    restart)
        require_termux
        [ -d "$SVDIR/$SVC" ] || die "Not set up yet. Run: tx sensors start"
        write_service; sv restart "$SVC" >/dev/null && ok "Restarted (enabled: $SENSORS_ALLOW)" ;;
    rebind)     # after SENSORS_BIND changes (tx lockdown): keeps a stopped service stopped
        [ -d "$SVDIR/$SVC" ] || exit 0
        write_service
        if [ "$(sv status "$SVC" 2>/dev/null | cut -d: -f1)" = run ]; then sv restart "$SVC" >/dev/null || die "The sensors API didn't restart"; fi
        ok "Sensors API: $([ "$SENSORS_BIND" = 127.0.0.1 ] && echo private || echo "open to the Wi-Fi")" ;;
    port) echo "$SENSORS_PORT" ;;
    status)
        if ! is_termux; then phone_reach; exec ssh -o ConnectTimeout=8 "$PHONE_HOST" "tx sensors status"; fi
        st=$(sv status "$SVC" 2>/dev/null | cut -d: -f1)
        if [ "$st" = run ]; then ok "Service running"; else warn "Service ${st:-not set up} (tx sensors start)"; fi
        if curl -fsS -m 3 "http://127.0.0.1:$SENSORS_PORT/health" >/dev/null 2>&1; then ok "Answering on port $SENSORS_PORT"
        else warn "Not answering on port $SENSORS_PORT"; fi
        echo "  Enabled: $SENSORS_ALLOW" ;;
    token)
        if ! is_termux; then phone_reach; exec ssh -o ConnectTimeout=8 "$PHONE_HOST" "tx sensors token $*"; fi
        if [ "${1:-}" = --rotate ]; then
            make_token; ok "New token made; the old one stops working now (no restart needed)"
        fi
        [ -s "$TOKEN_FILE" ] || die "No token yet. Run: tx sensors start"
        cat "$TOKEN_FILE"; echo ;;
    url)
        if ! is_termux; then phone_reach; exec ssh -o ConnectTimeout=8 "$PHONE_HOST" "tx sensors url"; fi
        ip=$(local_ip); ts=$(tailscale_ip)
        if [ "$SENSORS_BIND" = 127.0.0.1 ]; then ip=""; ts=""; echo "Private to the phone. Camera page from the Mac: tx open camera"; fi
        echo "From an app on the phone:  http://127.0.0.1:$SENSORS_PORT"
        [ -n "$ip" ] && echo "From your Wi-Fi:           http://$ip:$SENSORS_PORT"
        [ -n "$ts" ] && echo "From anywhere (Tailscale): http://$ts:$SENSORS_PORT"
        echo
        echo "Example (token: tx sensors token):"
        echo "  curl -H \"Authorization: Bearer \$TOKEN\" http://${ip:-127.0.0.1}:$SENSORS_PORT/battery"
        echo
        echo "Camera page (live view, photos, torch, recent motion; asks for the token):"
        echo "  http://${ip:-127.0.0.1}:$SENSORS_PORT/camera"
        echo
        echo "Live video (IP Webcam app on port 8090), open in a browser or VLC:"
        echo "  http://${ip:-127.0.0.1}:$SENSORS_PORT/stream?token=\$TOKEN"
        echo
        echo "Keep it off public tunnels: anyone with the token can use what's enabled." ;;
    call)
        if is_termux || [ -n "${TX_SENSORS_LOCAL:-}" ]; then call_local "$@"
        else
            phone_reach
            exec ssh -o BatchMode=yes -o ConnectTimeout=8 "$PHONE_HOST" "tx sensors call $(printf '%q ' "$@")"
        fi ;;
    -h|--help|help) usage ;;
    *) die "Unknown: tx sensors $cmd. See: tx sensors help" ;;
esac

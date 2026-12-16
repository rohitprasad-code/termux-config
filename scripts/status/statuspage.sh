#!/usr/bin/env bash
# A public uptime page for your apps, built from the watchdog's health checks
# and served as a tx app. Shows app names and up/down history only.
#
# Usage:
#   tx status-page enable     build it and run it as the app "status" (STATUS_APP)
#   tx status-page build      rebuild now (the watchdog rebuilds it every round)
#   tx status-page disable    remove the app (history is kept)
#   tx status-page url        where to see it, and how to make it public
#
# Settings: STATUS_TITLE, STATUS_DAYS (history shown, max 90), STATUS_APPS (which
# apps to show; empty = all).

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

DIR="$APPS_DIR/$STATUS_APP"
UPTIME_DIR="${UPTIME_DIR:-$HOME/.local/share/termux-config/uptime}"

build() {
    local py; py=$(command -v python || command -v python3) || need_pkg python
    py=$(command -v python || command -v python3)
    UPTIME_DIR="$UPTIME_DIR" APPS_DIR="$APPS_DIR" STATUS_APP="$STATUS_APP" STATUS_TITLE="$STATUS_TITLE" \
    STATUS_DAYS="$STATUS_DAYS" STATUS_APPS="$STATUS_APPS" WATCHDOG_INTERVAL="$WATCHDOG_INTERVAL" \
        "$py" "$TX_ROOT/scripts/status/build.py" "$DIR/public/index.html" || die "Building the status page failed"
}

port() { sed -n 's/^PORT=//p' "$DIR/.tx-app" 2>/dev/null; }

case "${1:-url}" in
    enable)
        build; ok "Built $DIR/public/index.html"
        # Serve only public/, so the app's own settings file is never exposed
        bash "$TX_ROOT/scripts/server/app.sh" deploy "$DIR" "$STATUS_APP" \
            --cmd 'python -m http.server $PORT --directory public' --health / || exit 1
        echo
        echo "  Public URL: tx tunnel quick $(port)   (or a permanent tunnel: tx tunnel install)"
        echo "  The watchdog updates it every ${WATCHDOG_INTERVAL}s (tx watchdog status)." ;;
    build) build; ok "Rebuilt $DIR/public/index.html" ;;
    disable)
        [ -f "$DIR/.tx-app" ] || { ok "Status page wasn't enabled"; exit 0; }
        bash "$TX_ROOT/scripts/server/app.sh" rm "$STATUS_APP" --purge
        ok "Status page removed (uptime history kept in $UPTIME_DIR)" ;;
    url)
        [ -f "$DIR/.tx-app" ] || die "Not enabled. Run: tx status-page enable"
        p=$(port); ip=$(local_ip)
        echo "  Local:  http://localhost:$p"
        [ -n "$ip" ] && echo "  Wi-Fi:  http://$ip:$p"
        echo "  Public: tx tunnel quick $p" ;;
    -h|--help|help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Usage: tx status-page enable|build|disable|url" ;;
esac

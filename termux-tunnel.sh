#!/usr/bin/env bash

# Exposes services on this phone beyond your Wi-Fi.
#
# Usage:
#   ./termux-tunnel.sh quick [port]       # temporary public URL via Cloudflare (no account), default port 8080
#   ./termux-tunnel.sh install <TOKEN>    # permanent Cloudflare Tunnel as an auto-restarting service
#   ./termux-tunnel.sh remove             # stop and remove the permanent tunnel service
#   ./termux-tunnel.sh tailscale          # how to set up private access from anywhere (SSH etc.)
#
# Get a TOKEN: Cloudflare dashboard > Zero Trust > Networks > Tunnels > Create tunnel,
# then add a Public Hostname (e.g. app.yourdomain.com -> http://localhost:8080).

set -e

SVDIR="${SVDIR:-$PREFIX/var/service}"
SVC_DIR="$SVDIR/cloudflared"
TOKEN_FILE="$HOME/.cloudflared/token"

need_cloudflared() {
    if ! command -v cloudflared >/dev/null 2>&1; then
        echo "📦 Installing cloudflared..."
        pkg install -y cloudflared
    fi
}

case "${1:-}" in
    quick)
        need_cloudflared
        PORT="${2:-8080}"
        echo "🌐 Starting a temporary tunnel to http://localhost:$PORT"
        echo "   The public https://*.trycloudflare.com URL appears below. Ctrl+C to stop."
        echo "   ⚠️  Anyone with the URL can reach this port."
        exec cloudflared tunnel --no-autoupdate --url "http://localhost:$PORT"
        ;;

    install)
        TOKEN="${2:-}"
        if [ -z "$TOKEN" ]; then
            echo "❌ Usage: $0 install <TOKEN>"
            exit 1
        fi
        need_cloudflared
        if ! command -v sv-enable >/dev/null 2>&1; then
            echo "❌ termux-services not found. Run ./termux-server-setup.sh first."
            exit 1
        fi

        mkdir -p "$(dirname "$TOKEN_FILE")"
        ( umask 077; printf '%s' "$TOKEN" > "$TOKEN_FILE" )

        mkdir -p "$SVC_DIR/log"
        cat > "$SVC_DIR/run" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
exec cloudflared tunnel --no-autoupdate run --token "\$(cat "$TOKEN_FILE")"
EOF
        mkdir -p "$PREFIX/var/log/sv/cloudflared"
        cat > "$SVC_DIR/log/run" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
exec svlogd -tt "$PREFIX/var/log/sv/cloudflared"
EOF
        chmod +x "$SVC_DIR/run" "$SVC_DIR/log/run"

        sleep 2   # give runsvdir time to pick up the new service
        sv-enable cloudflared
        echo "✅ Cloudflare Tunnel installed as a service."
        echo "   Status: sv status cloudflared"
        echo "   Logs:   tail -f $PREFIX/var/log/sv/cloudflared/current"
        ;;

    remove)
        sv-disable cloudflared 2>/dev/null || true
        sv down cloudflared 2>/dev/null || true
        rm -rf "$SVC_DIR"
        rm -f "$TOKEN_FILE"
        echo "✅ Cloudflare Tunnel service removed."
        ;;

    tailscale)
        cat <<'EOF'
Tailscale gives your phone a stable private IP reachable from your Mac anywhere,
without exposing anything publicly. Best choice for SSH.

  1. Install the Tailscale app on Android (Play Store / F-Droid) and sign in.
  2. Install Tailscale on your Mac and sign in with the same account.
  3. Find the phone's Tailscale IP (100.x.x.x) in the app, or its MagicDNS name.
  4. On the Mac, add an entry to ~/.ssh/config using that IP, e.g.:

       Host phone-ts
           HostName 100.x.x.x
           Port 8022
           User <termux-user>

  Termux itself doesn't need anything installed: the Android app handles the VPN.
EOF
        ;;

    *)
        sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac

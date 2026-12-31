#!/usr/bin/env bash
# Reach the phone from outside your Wi-Fi.
#
# Usage:
#   tx tunnel quick [port]            temporary public URL, no account (default: HTTP_PORT, 8080)
#   tx tunnel install <TOKEN> [name]  permanent Cloudflare Tunnel as a service (default name: main)
#   tx tunnel remove [name]           remove a permanent tunnel (default name: main)
#   tx tunnel list                    show installed tunnels
#   tx tunnel tailscale               private access from anywhere (best for SSH)
#
# TOKEN: Cloudflare dashboard > Zero Trust > Networks > Tunnels > Create tunnel,
# then add a Public Hostname (e.g. app.example.com -> http://localhost:8080).
# Each name gets its own service, so several tunnels can run side by side.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

TOKEN_DIR="$HOME/.cloudflared"

svc_name() { echo "cloudflared-${1:-main}"; }

valid_name() { [[ "$1" =~ ^[a-z0-9-]+$ ]] || die "Tunnel name must be lowercase letters, digits or '-'"; }

usage() { sed -n '3,14p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

case "${1:-}" in
    quick)
        PORT="${2:-$HTTP_PORT}"
        [[ "$PORT" =~ ^[0-9]+$ ]] || die "Port must be a number"
        PORT=$((10#$PORT))
        if what=$(private_port "$PORT"); then
            die "Port $PORT is $what. It won't be put on the public internet; from away, use Tailscale (tx tunnel tailscale)."
        fi
        require_termux
        need_pkg cloudflared
        if ! port_in_use "$PORT"; then
            warn "Nothing is listening on port $PORT yet. Start your app first (e.g. tx server serve)."
        fi
        acquire_lock "tunnel-quick-$PORT"
        info "Temporary tunnel to http://localhost:$PORT"
        echo "  The https://*.trycloudflare.com URL appears below. Ctrl+C to stop."
        warn "Anyone with the URL can reach this port."
        cloudflared tunnel --no-autoupdate --url "http://localhost:$PORT"
        ;;

    install)
        require_termux
        TOKEN="${2:-}"; NAME="${3:-main}"
        [ -z "$TOKEN" ] && die "Usage: tx tunnel install <TOKEN> [name]"
        valid_name "$NAME"
        services_available || die "Service manager missing. Run 'tx server setup' first."
        need_pkg cloudflared
        acquire_lock "tunnel-install-$NAME"

        SVC=$(svc_name "$NAME"); SVC_DIR="$SVDIR/$SVC"; TOKEN_FILE="$TOKEN_DIR/$NAME.token"
        LOG_DIR="$PREFIX/var/log/sv/$SVC"
        mkdir -p "$TOKEN_DIR" "$SVC_DIR/log" "$LOG_DIR"
        chmod 700 "$TOKEN_DIR"
        ( umask 077; printf '%s' "$TOKEN" > "$TOKEN_FILE" )

        # Token goes in via env var so it doesn't show up in `ps`
        cat > "$SVC_DIR/run" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
TUNNEL_TOKEN="\$(cat "$TOKEN_FILE")" exec cloudflared tunnel --no-autoupdate run
EOF
        cat > "$SVC_DIR/log/run" <<EOF
#!/data/data/com.termux/files/usr/bin/sh
exec svlogd -tt "$LOG_DIR"
EOF
        chmod +x "$SVC_DIR/run" "$SVC_DIR/log/run"

        for _ in 1 2 3 4 5 6; do [ -e "$SVC_DIR/supervise" ] && break; sleep 1; done
        sv-enable "$SVC" >/dev/null 2>&1 || sv up "$SVC"
        sleep 2
        if sv status "$SVC" | grep -q '^run:'; then ok "Tunnel '$NAME' running as $SVC"
        else warn "Not running yet. Check: tail $LOG_DIR/current"; fi
        echo "  Logs: tail -f $LOG_DIR/current"
        ;;

    remove)
        require_termux
        NAME="${2:-main}"; valid_name "$NAME"
        SVC=$(svc_name "$NAME")
        [ -d "$SVDIR/$SVC" ] || die "No tunnel named '$NAME'. See: tx tunnel list"
        sv-disable "$SVC" >/dev/null 2>&1 || true
        sv down "$SVC" >/dev/null 2>&1 || true
        rm -rf "${SVDIR:?}/$SVC" "$TOKEN_DIR/$NAME.token"
        ok "Removed tunnel '$NAME'"
        ;;

    list)
        found=0
        for d in "$SVDIR"/cloudflared-*/; do
            [ -d "$d" ] || continue
            found=1; svc=$(basename "$d")
            echo "  ${svc#cloudflared-}: $(sv status "$svc" 2>/dev/null | cut -d: -f1)"
        done
        [ "$found" = 0 ] && echo "  No permanent tunnels. Add one: tx tunnel install <TOKEN>"
        ;;

    tailscale)
        cat <<EOF
Tailscale gives the phone a private 100.x.x.x IP you can reach from anywhere,
with nothing exposed publicly. Best choice for SSH.

  1. Install the Tailscale app on Android and sign in.
  2. Install Tailscale on the Mac and sign in with the same account.
  3. On the phone run: tx ssh info
     It prints an extra "-ts" config block for the Tailscale IP.

Nothing to install inside Termux; the Android app handles the VPN.
EOF
        ;;

    ""|-h|--help|help) usage 0 ;;
    *) warn "Unknown option '$1'"; usage 1 ;;
esac

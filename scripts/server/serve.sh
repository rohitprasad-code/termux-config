#!/usr/bin/env bash
# Serves a folder over HTTP on the first free port, so it never clashes with
# something already running. Hidden files (.env, .git...) are never served.
#
# Usage: tx server serve [dir] [port]
#   dir   defaults to ~/storage/shared/Download if it exists, else the current folder
#   port  defaults to the first free port from HTTP_PORT (8080) upward

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

DEFAULT_DIR="$PWD"
[ -d "$HOME/storage/shared/Download" ] && DEFAULT_DIR="$HOME/storage/shared/Download"
DIR="${1:-$DEFAULT_DIR}"
[ -d "$DIR" ] || die "Folder not found: $DIR"

if [ -n "${2:-}" ]; then
    port_in_use "$2" && die "Port $2 is busy. Omit the port to pick a free one."
    PORT="$2"
else
    PORT=$(free_port "$HTTP_PORT")
fi
[ "$PORT" -lt 1024 ] && die "Ports below 1024 need root; use 1024 or higher."

need_pkg python

IP=$(local_ip)
info "Serving $DIR"
echo "  Local:   http://localhost:$PORT"
[ -n "$IP" ] && echo "  Wi-Fi:   http://$IP:$PORT"
TS=$(tailscale_ip); [ -n "$TS" ] && echo "  Tailscale: http://$TS:$PORT"
echo "  Public:  tx tunnel quick $PORT   (in another session)"
echo "  Ctrl+C to stop."
HOST=0.0.0.0 PORT="$PORT" exec python "$TX_ROOT/scripts/server/static.py" "$DIR"

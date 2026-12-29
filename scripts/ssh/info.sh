#!/usr/bin/env bash
# Starts sshd (once) and prints how to connect to this phone from your Mac:
# a one-line ssh command and a ready-to-paste ~/.ssh/config block.
#
# Usage: tx ssh info [host-alias]
#   Defaults: alias = HOST_ALIAS or "termux-<model>", port = SSH_PORT (8022),
#   IP = Wi-Fi IP, plus a second block for the Tailscale IP when connected.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux

ensure_sshd

USER_NAME=$(whoami)
ALIAS="${1:-$(default_host_alias)}"
KEY_LINE=""
[ -n "$IDENTITY_FILE" ] && KEY_LINE=$'\n'"    IdentityFile $IDENTITY_FILE"

WIFI_IP=$(local_ip)
TS_IP=$(tailscale_ip)
[ -z "$WIFI_IP" ] && [ -z "$TS_IP" ] && die "No network address found. Connect to Wi-Fi or Tailscale."

block() {
    printf 'Host %s\n    HostName %s\n    Port %s\n    User %s%s\n' "$1" "$2" "$SSH_PORT" "$USER_NAME" "$KEY_LINE"
}

CONFIG=""
[ -n "$WIFI_IP" ] && CONFIG="$(block "$ALIAS" "$WIFI_IP")"
[ -n "$TS_IP" ]   && CONFIG="${CONFIG:+$CONFIG$'\n\n'}$(block "$ALIAS-ts" "$TS_IP")"

info "Quick connect (paste on the Mac)"
[ -n "$WIFI_IP" ] && echo "  ssh -p $SSH_PORT $USER_NAME@$WIFI_IP"
[ -n "$TS_IP" ]   && echo "  ssh -p $SSH_PORT $USER_NAME@$TS_IP   # Tailscale, works anywhere"
echo
info "Or add this to the Mac's ~/.ssh/config, then run: ssh $ALIAS"
echo
echo "$CONFIG"
[ -n "$TS_IP" ] && echo "Tip: with Tailscale on the Mac too, 'tx connect' there saves both addresses under one name."
echo
if has termux-clipboard-set; then
    printf '%s\n' "$CONFIG" | termux-clipboard-set && ok "Config block copied to the Android clipboard"
fi

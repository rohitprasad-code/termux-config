#!/usr/bin/env bash
# Run on the MAC. Copies the Mac's public key to the phone so you log in without a password.
# Asks for the phone's Termux password once (set it on the phone with `passwd`).
# Safe to re-run: ssh-copy-id skips keys that are already there.
#
# Usage: tx ssh trust <user@phone-ip | host-alias> [port]
#   user@ip     e.g. u0_a324@192.168.1.6   (port defaults to SSH_PORT, 8022)
#   host-alias  an entry from `tx ssh info` already in ~/.ssh/config (uses its port)

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_mac

TARGET="${1:-}"
[ -z "$TARGET" ] && die "Usage: tx ssh trust <user@phone-ip | host-alias> [port]
  Get both values by running 'tx ssh info' on the phone."
has ssh-copy-id || die "ssh-copy-id not found (it ships with macOS; check your PATH)."

# Pick the key: IDENTITY_FILE > id_ed25519 > id_rsa > create ed25519
KEY="${IDENTITY_FILE/#\~/$HOME}"
if [ -z "$KEY" ]; then
    for k in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_rsa"; do
        [ -f "$k.pub" ] && { KEY="$k"; break; }
    done
fi
if [ -z "$KEY" ] || [ ! -f "$KEY.pub" ]; then
    warn "No SSH key found on this Mac; creating one."
    "$TX_ROOT/scripts/ssh/keygen.sh" ed25519 >/dev/null
    KEY="$HOME/.ssh/id_ed25519"
fi
ok "Using key $KEY.pub"

PORT_ARGS=()
if [ -n "${2:-}" ]; then
    PORT_ARGS=(-p "$2")
elif [[ "$TARGET" == *@* ]]; then
    PORT_ARGS=(-p "$SSH_PORT")
fi

info "Copying key to $TARGET (enter the phone's Termux password when asked)"
ssh-copy-id -i "$KEY.pub" "${PORT_ARGS[@]}" -o StrictHostKeyChecking=accept-new "$TARGET" \
    || die "Could not copy the key. Check the IP, user, password, and that sshd is running (tx ssh info)."

if ssh -o BatchMode=yes -o ConnectTimeout=5 "${PORT_ARGS[@]}" "$TARGET" true 2>/dev/null; then
    ok "Passwordless login works. Next on the phone: tx ssh harden"
else
    warn "Key copied, but the test login failed. Try: ssh -v ${PORT_ARGS[*]} $TARGET"
fi

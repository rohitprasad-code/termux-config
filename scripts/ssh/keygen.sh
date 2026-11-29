#!/usr/bin/env bash
# Creates an SSH key on this device (if none exists) and prints the public key.
# Works on the phone and on the Mac.
#
# Usage: tx ssh keygen [type]     type: ed25519 (default) | rsa

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
acquire_lock ssh-keygen

TYPE="${1:-$SSH_KEY_TYPE}"
case "$TYPE" in
    ed25519) KEY="$HOME/.ssh/id_ed25519"; ARGS=(-t ed25519) ;;
    rsa)     KEY="$HOME/.ssh/id_rsa";     ARGS=(-t rsa -b 4096) ;;
    *) die "Unknown key type '$TYPE' (use ed25519 or rsa)" ;;
esac

mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"

if [ -f "$KEY" ]; then
    ok "Key already exists: $KEY (not overwritten)"
else
    info "Generating $TYPE key at $KEY"
    ssh-keygen "${ARGS[@]}" -C "$(whoami)@$(uname -n)-$(date +%Y%m%d)" -N "" -f "$KEY" >/dev/null
    ok "Created $KEY"
fi

echo
echo "${C_B}Public key${C_N} (add this to the other machine's ~/.ssh/authorized_keys):"
echo
cat "$KEY.pub"
echo
if has termux-clipboard-set; then
    termux-clipboard-set < "$KEY.pub" && ok "Copied to the Android clipboard"
elif has pbcopy; then
    pbcopy < "$KEY.pub" && ok "Copied to the Mac clipboard"
fi

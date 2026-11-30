#!/usr/bin/env bash
# Lets a computer log into the phone with its SSH key.
#
# On the MAC: copies the Mac's key to the phone (asks the phone's password once).
#   tx ssh trust <user@phone-ip | host-alias> [port]
#     user@ip     e.g. u0_a324@192.168.1.6   (port defaults to SSH_PORT, 8022)
#     host-alias  an entry from `tx ssh info` already in ~/.ssh/config (uses its port)
#
# On the PHONE: adds another device's public key (works after `tx ssh harden`).
#   tx ssh trust "ssh-ed25519 AAAA... name"   key as an argument
#   tx ssh trust                              paste the key, or use the Android clipboard
#   tx ssh trust --list                       show trusted keys
#
# Safe to re-run: keys that are already trusted are skipped.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

if is_termux; then
    AUTH="$HOME/.ssh/authorized_keys"
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    touch "$AUTH" && chmod 600 "$AUTH"

    if [ "${1:-}" = "--list" ]; then
        info "Trusted keys in $AUTH"
        grep -nE '^(ssh-|ecdsa-|sk-)' "$AUTH" | awk '{c=$3; for(i=4;i<=NF;i++) c=c" "$i; print "  "$1" "(c?c:"(no comment)")}' \
            | sed 's/:ssh-[a-z0-9-]*/:/; s/:ecdsa-[a-z0-9-]*/:/'
        exit 0
    fi

    acquire_lock ssh-trust
    KEY_TEXT="${*:-}"
    if [ -z "$KEY_TEXT" ] && has termux-clipboard-get; then
        CLIP=$(timeout 5 termux-clipboard-get 2>/dev/null)
        if [[ "$CLIP" =~ ^(ssh-|ecdsa-|sk-) ]]; then
            KEY_TEXT="$CLIP"; ok "Using the key from the Android clipboard"
        fi
    fi
    if [ -z "$KEY_TEXT" ]; then
        echo "Paste the other device's public key (one line, from its ~/.ssh/id_ed25519.pub), then Enter:"
        echo "  (on a Mac: pbcopy < ~/.ssh/id_ed25519.pub copies it)"
        read -r KEY_TEXT
    fi
    KEY_TEXT=$(echo "$KEY_TEXT" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

    [[ "$KEY_TEXT" =~ ^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp[0-9]+|sk-[a-z0-9@.-]+)\ [A-Za-z0-9+/=]+ ]] \
        || die "That doesn't look like a public key. It should start with 'ssh-ed25519 AAAA...'."
    TMP=$(mktemp); echo "$KEY_TEXT" > "$TMP"
    ssh-keygen -l -f "$TMP" >/dev/null 2>&1 || { rm -f "$TMP"; die "Invalid public key."; }
    FP=$(ssh-keygen -l -f "$TMP" | awk '{print $2}'); rm -f "$TMP"

    BODY=$(echo "$KEY_TEXT" | awk '{print $2}')
    if grep -qF "$BODY" "$AUTH"; then
        ok "Already trusted ($FP)"
    else
        echo "$KEY_TEXT" >> "$AUTH"
        ok "Trusted $FP"
        echo "  That device can now connect with: ssh -p $SSH_PORT $(whoami)@$(local_ip)"
    fi
    exit 0
fi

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

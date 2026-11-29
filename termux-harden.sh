#!/usr/bin/env bash

# Disables SSH password login so only key-based auth works.
# Run this ONLY after confirming key login works (ssh from your Mac without a password).
# Usage: ./termux-harden.sh

set -e

SSHD_CONFIG="${PREFIX:-/data/data/com.termux/files/usr}/etc/ssh/sshd_config"
AUTH_KEYS="$HOME/.ssh/authorized_keys"

if [ ! -s "$AUTH_KEYS" ]; then
    echo "❌ $AUTH_KEYS is empty or missing. Add your Mac's public key first,"
    echo "   or you will lock yourself out."
    exit 1
fi

cp "$SSHD_CONFIG" "$SSHD_CONFIG.bak"
echo "Backed up config to $SSHD_CONFIG.bak"

set_option() {
    local key="$1" value="$2"
    if grep -qE "^[#[:space:]]*$key\b" "$SSHD_CONFIG"; then
        sed -i -E "s|^[#[:space:]]*$key\b.*|$key $value|" "$SSHD_CONFIG"
    else
        echo "$key $value" >> "$SSHD_CONFIG"
    fi
}

set_option PasswordAuthentication no
set_option KbdInteractiveAuthentication no
set_option PubkeyAuthentication yes
set_option PermitEmptyPasswords no

echo "Restarting sshd..."
pkill -x sshd 2>/dev/null || true
sshd

echo "✅ Password login disabled. Test a new SSH session before closing this one."
echo "   To undo: cp $SSHD_CONFIG.bak $SSHD_CONFIG && pkill sshd && sshd"

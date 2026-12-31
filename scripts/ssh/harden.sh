#!/usr/bin/env bash
# Turns off SSH password login so only keys work. Run after `tx ssh trust` succeeds.
#
# Usage: tx ssh harden          disable password login
#        tx ssh harden --undo   restore the most recent backup

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux
acquire_lock ssh-harden

SSHD_CONFIG="$PREFIX/etc/ssh/sshd_config"
BACKUP_GLOB="$BACKUP_DIR/sshd_config.*"

if [ "${1:-}" = "--undo" ]; then
    # shellcheck disable=SC2086
    LATEST=$(ls -1t $BACKUP_GLOB 2>/dev/null | head -n1)
    [ -z "$LATEST" ] && die "No backup found in $BACKUP_DIR"
    cp "$LATEST" "$SSHD_CONFIG"
    restart_sshd
    ok "Restored $LATEST and restarted sshd"
    exit 0
fi

AUTH_KEYS="$HOME/.ssh/authorized_keys"
if ! grep -qE '^(ssh-|ecdsa-)' "$AUTH_KEYS" 2>/dev/null; then
    die "No keys in $AUTH_KEYS. Run 'tx ssh trust' on the Mac first, or you'd be locked out."
fi

sshd -t -f "$SSHD_CONFIG" 2>/dev/null || die "Current sshd_config is invalid; fix it before hardening."

cp "$SSHD_CONFIG" "$BACKUP_DIR/sshd_config.$(timestamp)"
ok "Backed up sshd_config to $BACKUP_DIR"

set_option() {
    local key="$1" value="$2"
    if grep -qE "^[#[:space:]]*$key([[:space:]]|$)" "$SSHD_CONFIG"; then
        sed -i -E "s|^[#[:space:]]*$key([[:space:]].*)?$|$key $value|" "$SSHD_CONFIG"
    else
        echo "$key $value" >> "$SSHD_CONFIG"
    fi
}

restore() {
    # shellcheck disable=SC2086
    cp "$(ls -1t $BACKUP_GLOB | head -n1)" "$SSHD_CONFIG"
    die "$1 Restored the backup; nothing changed."
}

set_option Port "$SSH_PORT"
sshd_key_only "$SSHD_CONFIG" > "$SSHD_CONFIG.tmp" && cat "$SSHD_CONFIG.tmp" > "$SSHD_CONFIG"
rm -f "$SSHD_CONFIG.tmp"

sshd -t -f "$SSHD_CONFIG" || restore "The new config isn't valid."
# Ask sshd what it will really do, instead of trusting the file
sshd_refuses_passwords "$SSHD_CONFIG" || restore "sshd would still accept passwords."
if grep -qiE '^[[:space:]]*Match[[:space:]]' "$SSHD_CONFIG" "$PREFIX"/etc/ssh/sshd_config.d/*.conf 2>/dev/null; then
    warn "Your sshd config has Match blocks, which can turn passwords back on for some logins. Check them."
fi

restart_sshd
ok "Password login disabled (port $SSH_PORT)."
warn "Open a NEW ssh session to test before closing this one. Undo: tx ssh harden --undo"

#!/usr/bin/env bash
# Checks the required pieces and says how to fix anything missing.
# Usage: tx doctor

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

FAIL=0
pass()  { echo "  ${C_G}✓${C_N} $1"; }
fail()  { echo "  ${C_R}✗${C_N} $1"; echo "      fix: $2"; FAIL=1; }
maybe() { echo "  ${C_Y}-${C_N} $1 (optional): $2"; }

if ! is_termux; then
    info "Mac checks"
    has ssh-copy-id && pass "ssh-copy-id" || fail "ssh-copy-id missing" "it ships with macOS; check PATH"
    if [ -f "$HOME/.ssh/id_ed25519.pub" ] || [ -f "$HOME/.ssh/id_rsa.pub" ]; then pass "SSH key"
    else fail "No SSH key" "tx ssh keygen"; fi
    has tailscale || [ -d /Applications/Tailscale.app ] && pass "Tailscale" || maybe "Tailscale" "for access away from home Wi-Fi"
    exit $FAIL
fi

info "Required"
[[ "$(getprop ro.build.version.sdk 2>/dev/null)" -ge 24 ]] && pass "Android 7+" || fail "Android too old" "Termux needs Android 7 or newer"
if [ -n "${TERMUX_APK_RELEASE:-}" ] && [ "$TERMUX_APK_RELEASE" = "GOOGLE_PLAY_STORE" ]; then
    warn "Termux from Play Store: Termux:Boot and Termux:API add-ons must come from the same source"
fi
has sshd && pass "openssh" || fail "openssh missing" "pkg install openssh"
[ -f "$PREFIX/etc/ssh/ssh_host_ed25519_key" ] || [ -f "$PREFIX/etc/ssh/ssh_host_rsa_key" ] \
    && pass "sshd host keys" || fail "sshd host keys missing" "run 'sshd' once"
if grep -qE '^(ssh-|ecdsa-)' "$HOME/.ssh/authorized_keys" 2>/dev/null; then pass "authorized_keys has a key"
else fail "No key in authorized_keys" "'passwd' on the phone, then 'tx ssh trust' on the Mac"; fi
[ -f "$HOME/.ssh/config.d/termux-config.conf" ] && pass "dotfiles installed" || fail "dotfiles not installed" "tx setup dotfiles"

info "Shell"
[ -d "$HOME/.oh-my-zsh" ] && pass "Oh My Zsh" || fail "Oh My Zsh missing" "tx setup zsh"
[ -d "$HOME/.oh-my-zsh/custom/themes/powerlevel10k" ] && pass "Powerlevel10k" || fail "Powerlevel10k missing" "tx setup zsh"
for p in zsh-autosuggestions zsh-syntax-highlighting; do
    [ -d "$HOME/.oh-my-zsh/custom/plugins/$p" ] && pass "$p" || fail "$p missing" "tx setup zsh"
done

info "Always-on server"
services_available && pass "termux-services" || fail "termux-services missing" "tx server setup"
pgrep -f runsvdir >/dev/null && pass "service manager running" || fail "service manager not running" "restart Termux, or tx server setup"
has termux-wake-lock && pass "termux-api package" || fail "termux-api package missing" "pkg install termux-api"
if has termux-battery-status && timeout 5 termux-battery-status >/dev/null 2>&1; then pass "Termux:API app"
else fail "Termux:API app not responding" "install the Termux:API app (same source as Termux)"; fi
ls "$HOME/.termux/boot/"*.sh >/dev/null 2>&1 && pass "boot script" || fail "No boot script" "tx server setup"
echo "  ${C_Y}?${C_N} Termux:Boot app installed and opened once  (can't check from here)"
echo "  ${C_Y}?${C_N} Battery set to Unrestricted for Termux + Termux:Boot  (can't check from here)"

info "Optional"
[ -d "$HOME/storage/shared" ] && pass "storage access" || maybe "storage access" "tx setup storage"
[ -n "$(tailscale_ip)" ] && pass "Tailscale connected" || maybe "Tailscale" "remote SSH from anywhere: tx tunnel tailscale"
has cloudflared && pass "cloudflared" || maybe "cloudflared" "public web URLs: tx tunnel quick"
grep -qE '^PasswordAuthentication no' "$PREFIX/etc/ssh/sshd_config" 2>/dev/null \
    && pass "password login disabled" || maybe "password login still on" "tx ssh harden (after key login works)"

echo
[ $FAIL = 0 ] && info "All required checks passed." || info "Fix the ✗ items above."
exit $FAIL

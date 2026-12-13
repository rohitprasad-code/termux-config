#!/usr/bin/env bash
# Makes Termux an always-on server: runit services that auto-restart, start on boot,
# and a wake lock. Safe to re-run.
#
# Usage: tx server setup
#   Services enabled: SERVICES (default "sshd crond")
#   Extra packages:   EXTRA_PACKAGES (default "tmux htop")

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux
acquire_lock server-setup

info "Installing packages"
pkg update -y >/dev/null 2>&1 || warn "pkg update failed; continuing with cached lists"
# shellcheck disable=SC2086
# Output (including apt's "no stable CLI interface" warning) is shown only if it fails
PKG_LOG=$(mktemp)
if ! pkg install -y termux-services termux-api openssh cronie procps iproute2 $EXTRA_PACKAGES >"$PKG_LOG" 2>&1; then
    cat "$PKG_LOG"; rm -f "$PKG_LOG"; die "Package install failed"
fi
rm -f "$PKG_LOG"
ok "Packages installed"

info "Starting the service manager"
if ! pgrep -f runsvdir >/dev/null; then
    if has service-daemon; then
        service-daemon start >/dev/null 2>&1
    else
        # shellcheck disable=SC1091
        . "$PREFIX/etc/profile.d/start-services.sh"
    fi
fi
for _ in 1 2 3 4 5; do pgrep -f runsvdir >/dev/null && break; sleep 1; done
pgrep -f runsvdir >/dev/null || die "Service manager didn't start. Restart Termux and run 'tx server setup' again."
ok "runsvdir running"

info "Enabling services: $SERVICES"
for svc in $SERVICES; do
    if [ ! -d "$SVDIR/$svc" ]; then
        warn "$svc: no service definition (is its package installed?)"; continue
    fi
    if [ "$svc" = "sshd" ] && pgrep -x sshd >/dev/null && ! sv status sshd 2>/dev/null | grep -q '^run:'; then
        pkill -x sshd   # hand a manually started sshd over to runit so there's only one
    fi
    sv-enable "$svc" >/dev/null 2>&1
    sleep 1
    if sv status "$svc" 2>/dev/null | grep -q '^run:'; then ok "$svc running"; else warn "$svc not running yet: sv status $svc"; fi
done

info "Start on boot"
BOOT_SCRIPT="$HOME/.termux/boot/10-termux-config.sh"
mkdir -p "$(dirname "$BOOT_SCRIPT")"
cat > "$BOOT_SCRIPT" <<'EOF'
#!/data/data/com.termux/files/usr/bin/sh
# Managed by termux-config (tx server setup)
termux-wake-lock
. "$PREFIX/etc/profile.d/start-services.sh"
bash "$PREFIX/bin/tx" watchdog start >/dev/null 2>&1 || true
EOF
chmod +x "$BOOT_SCRIPT"
ok "$BOOT_SCRIPT"

info "Watchdog"
bash "$TX_ROOT/scripts/server/watchdog.sh" start

info "Wake lock"
if termux-wake-lock 2>/dev/null; then ok "Held"; else warn "Needs the Termux:API app"; fi

cat <<EOF

${C_B}Do these once on the phone (required):${C_N}
  1. Install Termux:Boot (F-Droid) and open it once.
  2. Settings > Apps > Termux and Termux:Boot > Battery > Unrestricted.
  3. Android 12+: from your Mac run 'tx headless' so Android stops killing
     background processes (the phantom process killer).

Check everything: tx server status
EOF

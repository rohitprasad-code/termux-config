#!/usr/bin/env bash

# Turns Termux into an always-on server:
#   - installs termux-services (runit) so daemons auto-restart
#   - enables sshd and crond as services
#   - creates a Termux:Boot script so everything starts after a phone reboot
#   - takes a wake lock so Android doesn't sleep the CPU
#
# Usage: ./termux-server-setup.sh
# Requires the Termux:Boot app (F-Droid) for start-on-boot, and battery
# optimization turned OFF for Termux and Termux:Boot in Android settings.

set -e

echo "📦 Installing packages..."
pkg update -y
pkg install -y termux-services termux-api openssh cronie tmux htop

# termux-services needs a new shell (or sourcing) before sv works
SVDIR="$PREFIX/var/service"
export SVDIR
if [ -f "$PREFIX/etc/profile.d/start-services.sh" ]; then
    # shellcheck disable=SC1091
    . "$PREFIX/etc/profile.d/start-services.sh"
fi

echo "⚙️  Enabling services..."
pkill -x sshd 2>/dev/null || true   # let runit own sshd from now on
for svc in sshd crond; do
    if [ -d "$SVDIR/$svc" ]; then
        sv-enable "$svc" && echo "  ✅ $svc enabled"
    else
        echo "  ⚠️  $svc service not found (restart Termux and re-run)"
    fi
done

echo "🔁 Creating Termux:Boot script..."
BOOT_DIR="$HOME/.termux/boot"
mkdir -p "$BOOT_DIR"
cat > "$BOOT_DIR/start-server.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/sh
termux-wake-lock
. $PREFIX/etc/profile.d/start-services.sh
EOF
chmod +x "$BOOT_DIR/start-server.sh"
echo "  ✅ $BOOT_DIR/start-server.sh"

echo "🔒 Taking wake lock..."
termux-wake-lock || echo "  ⚠️  Install the Termux:API app for wake lock support"

echo ""
echo "========================================================="
echo "✅ Server setup done."
echo ""
echo "Manual steps on the phone:"
echo "  1. Install Termux:Boot from F-Droid and open it once."
echo "  2. Settings > Apps > Termux (and Termux:Boot) > Battery > Unrestricted."
echo ""
echo "Manage services:"
echo "  sv status sshd     sv restart sshd     sv-disable crond"
echo "  Logs: $PREFIX/var/log/sv/<service>/current"
echo "========================================================="

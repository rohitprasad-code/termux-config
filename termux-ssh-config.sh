#!/usr/bin/env bash

# Generates an SSH config block for connecting to this phone from your Mac.
# Paste the printed block into your Mac's ~/.ssh/config.
#
# Usage: ./termux-ssh-config.sh [host-alias]
#   IDENTITY_FILE=~/.ssh/id_ed25519 ./termux-ssh-config.sh   # key path on the Mac

if ! pgrep -x "sshd" > /dev/null; then
    echo "Starting sshd..."
    sshd
fi

USER=$(whoami)
HOST_ALIAS="${1:-$USER}"
IDENTITY_FILE="${IDENTITY_FILE:-~/.ssh/id_rsa}"

get_ip() {
    local ip=""
    if command -v ip >/dev/null 2>&1; then
        ip=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n 1)
        [ -z "$ip" ] && ip=$(ip -4 addr 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | grep -v '^127\.' | head -n 1)
    fi
    if [ -z "$ip" ] && command -v ifconfig >/dev/null 2>&1; then
        ip=$(ifconfig 2>/dev/null | awk '/inet /{print $2}' | sed 's/addr://' | grep -v '^127\.' | head -n 1)
    fi
    echo "$ip"
}

IP=$(get_ip)
if [ -z "$IP" ]; then
    echo "⚠️  Could not detect the phone's IP. Replace [YOUR_PHONE_IP] manually."
    IP="[YOUR_PHONE_IP]"
fi

CONFIG_BLOCK="Host $HOST_ALIAS
    HostName $IP
    Port 8022
    User $USER
    IdentityFile $IDENTITY_FILE"

echo "========================================================="
echo "Add the following block to your Mac's ~/.ssh/config file:"
echo "========================================================="
echo ""
echo "$CONFIG_BLOCK"
echo ""
echo "========================================================="
echo "Then, you can connect from your Mac simply by typing:"
echo "ssh $HOST_ALIAS"
echo "========================================================="

if command -v termux-clipboard-set >/dev/null 2>&1; then
    echo -n "$CONFIG_BLOCK" | termux-clipboard-set
    echo "✅ This config block has been copied to your Android clipboard!"
fi

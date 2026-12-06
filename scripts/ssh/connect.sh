#!/usr/bin/env bash
# Run on the MAC. Finds the phone when its IP has changed and updates ~/.ssh/config.
#
# Usage: tx connect [alias] [user]
#   alias  the Host entry in ~/.ssh/config (default: phone)
#   user   Termux user, only needed when the alias doesn't exist yet (e.g. u0_a324)
#
# How it works: if the alias still connects, nothing changes. Otherwise it scans the
# Mac's local network(s) for SSH on SSH_PORT (8022), tries a key login on each, and
# writes the IP that answers into the alias's HostName (backing up the config first).

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_mac
acquire_lock ssh-connect

ALIAS="${1:-phone}"
CONFIG="$HOME/.ssh/config"
touch "$CONFIG"

has_alias() { grep -qiE "^[[:space:]]*Host[[:space:]]+(.*[[:space:]])?$ALIAS([[:space:]]|\$)" "$CONFIG"; }

if has_alias; then
    USER_NAME=$(ssh -G "$ALIAS" 2>/dev/null | awk '/^user /{print $2}')
    PORT=$(ssh -G "$ALIAS" 2>/dev/null | awk '/^port /{print $2}')
    OLD_IP=$(ssh -G "$ALIAS" 2>/dev/null | awk '/^hostname /{print $2}')
else
    USER_NAME="${2:-}"
    PORT="$SSH_PORT"
    OLD_IP=""
    [ -z "$USER_NAME" ] && die "No '$ALIAS' entry in $CONFIG yet. Pass the Termux user once:
  tx connect $ALIAS u0_a324      (run 'whoami' in Termux to get it)"
fi
[ -n "${2:-}" ] && USER_NAME="$2"

try_login() {   # try_login <ip>: succeeds if our key logs into Termux there
    ssh -o BatchMode=yes -o ConnectTimeout=4 -o ControlPath=none \
        -o StrictHostKeyChecking=accept-new -p "$PORT" "$USER_NAME@$1" \
        'test -d /data/data/com.termux' 2>/dev/null
}

if [ -n "$OLD_IP" ] && try_login "$OLD_IP"; then
    ok "'$ALIAS' is reachable at $OLD_IP. Nothing to change."
    exit 0
fi
[ -n "$OLD_IP" ] && warn "'$ALIAS' doesn't answer at $OLD_IP. Searching the network..."

# Candidates: Tailscale-style 100.x peers aren't scannable, so scan each local /24
SUBNETS=$(ifconfig 2>/dev/null | awk '/inet /{print $2}' | grep -vE '^(127\.|169\.254\.)' | awk -F. '{print $1"."$2"."$3}' | sort -u)
[ -z "$SUBNETS" ] && die "Not connected to a network."

OPEN_FILE=$(mktemp)
for net in $SUBNETS; do
    info "Scanning $net.0/24 for port $PORT"
    for i in $(seq 1 254); do
        ( nc -z -G 1 "$net.$i" "$PORT" 2>/dev/null && echo "$net.$i" >> "$OPEN_FILE" ) &
    done
    wait
done

FOUND=""
while read -r ip; do
    [ -z "$ip" ] && continue
    if try_login "$ip"; then FOUND="$ip"; break; fi
    warn "$ip has port $PORT open but your key isn't accepted there"
done < <(sort -t. -k4 -n "$OPEN_FILE")
rm -f "$OPEN_FILE"

if [ -z "$FOUND" ]; then
    if [ -n "$OLD_IP" ] && ping -c1 -t2 "$OLD_IP" >/dev/null 2>&1; then
        die "$OLD_IP is on the network but SSH isn't answering, so sshd is probably not running.
  Open Termux on the phone (or run 'tx ssh info' there), then try again.
  If this happens after every reboot, check Termux:Boot and Battery > Unrestricted."
    fi
    die "Phone not found. Check that it's on the same Wi-Fi and Termux is open ('tx ssh info' on the phone)."
fi
ok "Found the phone at $FOUND"

BACKUP="$BACKUP_DIR/ssh_config.$(timestamp)"
cp "$CONFIG" "$BACKUP"
if has_alias; then
    # Replace HostName inside this alias's block only (add one if the block has none)
    awk -v alias="$ALIAS" -v ip="$FOUND" '
        function flush() { if (inblock && !done) { print "    HostName " ip }; inblock=0 }
        tolower($1)=="host" {
            flush(); n=split($0, a, /[[:space:]]+/); inblock=0; done=0
            for (i=2;i<=n;i++) if (a[i]==alias) inblock=1
            print; next
        }
        inblock && tolower($1)=="hostname" { print "    HostName " ip; done=1; next }
        { print }
        END { flush() }
    ' "$BACKUP" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
else
    printf '\nHost %s\n    HostName %s\n    Port %s\n    User %s\n' "$ALIAS" "$FOUND" "$PORT" "$USER_NAME" >> "$CONFIG"
fi
chmod 600 "$CONFIG"
ok "Updated '$ALIAS' in ~/.ssh/config (backup: $BACKUP)"
echo "  Connect: ssh $ALIAS"

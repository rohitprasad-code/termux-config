#!/usr/bin/env bash
# Run on the MAC. Finds the phone when its IP has changed and updates ~/.ssh/config.
# Also remembers its Tailscale address, so `ssh phone` and every tx command use
# Wi-Fi at home and Tailscale everywhere else.
#
# Usage: tx connect [alias] [user]
#        tx connect [alias] --tailscale <100.x.y.z>   save the Tailscale address yourself
#        tx connect [alias] --no-tailscale            forget it
#   alias  the Host entry in ~/.ssh/config (default: phone)
#   user   Termux user, only needed when the alias doesn't exist yet (e.g. u0_a324)
#
# How it works: if the alias still connects, nothing changes. Otherwise it scans the
# Mac's local network(s) for SSH on SSH_PORT (8022), tries a key login on each, and
# writes the IP that answers into the alias's HostName (backing up the config first).
# While connected it asks the phone for its Tailscale address and saves it once a
# login over it works, which needs Tailscale on for both the phone and this Mac.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_mac
acquire_lock ssh-connect

ALIAS=""; USER_ARG=""; SET_TS=""; FORGET_TS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --tailscale)
            SET_TS="${2:-}"; is_tailscale_ip "$SET_TS" || die "Usage: tx connect [alias] --tailscale <100.x.y.z> (see the Tailscale app)"
            shift 2 ;;
        --no-tailscale) FORGET_TS=1; shift ;;
        -h|--help|help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) die "Unknown option: $1. See: tx connect --help" ;;
        *) if [ -z "$ALIAS" ]; then ALIAS="$1"; else USER_ARG="$1"; fi; shift ;;
    esac
done
[ -n "$ALIAS" ] || ALIAS=phone
CONFIG="$HOME/.ssh/config"
mkdir -p "$HOME/.ssh"; touch "$CONFIG"

has_alias() { grep -qiE "^[[:space:]]*Host[[:space:]]+(.*[[:space:]])?$ALIAS([[:space:]]|\$)" "$CONFIG"; }

if has_alias; then
    USER_NAME=$(ssh -G "$ALIAS" 2>/dev/null | awk '/^user /{print $2}')
    PORT=$(ssh -G "$ALIAS" 2>/dev/null | awk '/^port /{print $2}')
    OLD_IP=$(ssh_config_get_hostname "$CONFIG" "$ALIAS")
else
    USER_NAME="$USER_ARG"
    PORT="$SSH_PORT"
    OLD_IP=""
    [ -z "$USER_NAME" ] && die "No '$ALIAS' entry in $CONFIG yet. Pass the Termux user once:
  tx connect $ALIAS u0_a324      (run 'whoami' in Termux to get it)"
fi
[ -n "$USER_ARG" ] && USER_NAME="$USER_ARG"

TS_IP=$(ssh_config_get_away "$CONFIG" "$ALIAS")
# HostName set to the Tailscale address by hand: keep it as the away address
if [ -z "$TS_IP" ] && is_tailscale_ip "$OLD_IP"; then TS_IP="$OLD_IP"; fi

try_login() {   # try_login <ip>: succeeds if our key logs into Termux there
    ssh -o BatchMode=yes -o ConnectTimeout=4 -o ControlPath=none \
        -o StrictHostKeyChecking=accept-new -p "$PORT" "$USER_NAME@$1" \
        'test -d /data/data/com.termux' 2>/dev/null
}

# save <wifi-ip> <tailscale-ip or "">: writes both addresses, only if something changes
save() {
    local wifi="$1" ts="$2" backup new="$CONFIG.tmp" mid="$CONFIG.tmp2"
    if has_alias; then cp "$CONFIG" "$new"
    else { cat "$CONFIG"; printf '\nHost %s\n    HostName %s\n    Port %s\n    User %s\n' "$ALIAS" "$wifi" "$PORT" "$USER_NAME"; } > "$new"; fi
    if [ "$(ssh_config_get_hostname "$new" "$ALIAS")" != "$wifi" ]; then
        ssh_config_set_hostname "$new" "$ALIAS" "$wifi" > "$mid" && mv "$mid" "$new"
    fi
    [ "$ts" = "$wifi" ] && ts=""      # only one address known
    ssh_config_set_away "$new" "$ALIAS" "$wifi" "$PORT" "$ts" > "$mid" && mv "$mid" "$new"
    if cmp -s "$new" "$CONFIG"; then rm -f "$new"; return 0; fi
    backup="$BACKUP_DIR/ssh_config.$(timestamp)"
    cp "$CONFIG" "$backup"
    chmod 600 "$new"; cat "$new" > "$CONFIG"; rm -f "$new"     # keeps a symlinked config a symlink
    chmod 600 "$CONFIG"
    ok "Updated '$ALIAS' in ~/.ssh/config (backup: $backup)"
}

mac_ips() { ifconfig 2>/dev/null | awk '/inet /{print $2}'; }
mac_on_tailscale() { local ip; for ip in $(mac_ips); do is_tailscale_ip "$ip" && return 0; done; return 1; }

phone_ips() {   # phone_ips <reachable ip>: the phone's own addresses
    ssh -o BatchMode=yes -o ConnectTimeout=4 -o ControlPath=none -p "$PORT" "$USER_NAME@$1" \
        'ip -4 addr 2>/dev/null || /system/bin/ip -4 addr 2>/dev/null || ifconfig 2>/dev/null' 2>/dev/null \
        | grep -oE 'inet (addr:)?[0-9.]+' | grep -oE '[0-9.]+$' | grep -v '^127\.'
}

# Sets TS_IP to an address of the phone that works over Tailscale from this Mac.
learn_tailscale() {
    local ip seen=""
    for ip in $(phone_ips "$1"); do
        is_tailscale_ip "$ip" || continue
        seen=1
        [ "$ip" = "$TS_IP" ] && return 0
        if mac_on_tailscale && try_login "$ip"; then TS_IP="$ip"; return 0; fi
    done
    [ -n "$TS_IP" ] && return 0       # Tailscale is off right now; keep what we have
    if [ -n "$seen" ] && ! mac_on_tailscale; then
        echo "  To connect from anywhere: turn on Tailscale on this Mac (same account), then run tx connect again."
    else
        echo "  To connect from anywhere: turn on Tailscale on the phone and this Mac (same account), then run tx connect again."
    fi
    return 1
}

report() {
    echo "  Connect: ssh $ALIAS"
    if [ -n "$TS_IP" ] && [ "$TS_IP" != "$1" ]; then echo "  At home it uses $1, anywhere else $TS_IP (Tailscale)."; fi
}

if [ -n "$FORGET_TS" ]; then
    has_alias || die "No '$ALIAS' entry in $CONFIG"
    is_tailscale_ip "$OLD_IP" && die "'$ALIAS' only has a Tailscale address. Run tx connect at home first, so the Wi-Fi address is known."
    save "$OLD_IP" ""; ok "'$ALIAS' uses only $OLD_IP"; exit 0
fi

if [ -n "$SET_TS" ]; then
    try_login "$SET_TS" || die "Can't log in to the phone at $SET_TS. Is Tailscale on for both, and Termux open?"
    TS_IP="$SET_TS"
    if [ -z "$OLD_IP" ] || is_tailscale_ip "$OLD_IP"; then OLD_IP="$SET_TS"; fi
    save "$OLD_IP" "$TS_IP"; ok "The phone answers at $TS_IP"; report "$OLD_IP"; exit 0
fi

if [ -n "$OLD_IP" ] && ! is_tailscale_ip "$OLD_IP" && try_login "$OLD_IP"; then
    ok "'$ALIAS' is reachable at $OLD_IP."
    learn_tailscale "$OLD_IP" || true
    save "$OLD_IP" "$TS_IP"; report "$OLD_IP"
    exit 0
fi

if [ -n "$TS_IP" ] && try_login "$TS_IP"; then
    ok "'$ALIAS' is reachable over Tailscale at $TS_IP."
    # At home with a new Wi-Fi address? The phone can tell us, no scan needed.
    WIFI="${OLD_IP:-$TS_IP}"
    for ip in $(phone_ips "$TS_IP"); do
        is_tailscale_ip "$ip" && continue
        mac_ips | grep -q "^${ip%.*}\." || continue        # not on this Mac's network
        if try_login "$ip"; then WIFI="$ip"; ok "Same Wi-Fi too: $ip"; break; fi
    done
    save "$WIFI" "$TS_IP"; report "$WIFI"
    exit 0
fi
[ -n "$OLD_IP" ] && warn "'$ALIAS' doesn't answer at $OLD_IP${TS_IP:+ or $TS_IP}. Searching the network..."

# Tailscale's 100.x network can't be scanned, so scan each local /24
SUBNETS=$(mac_ips | while read -r ip; do is_tailscale_ip "$ip" || echo "$ip"; done | grep -vE '^(127\.|169\.254\.)' | awk -F. '{print $1"."$2"."$3}' | sort -u)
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
    die "Phone not found. Check that Termux is open ('tx ssh info' on the phone) and it's on the same Wi-Fi, or on Tailscale."
fi
ok "Found the phone at $FOUND"

learn_tailscale "$FOUND" || true
save "$FOUND" "$TS_IP"
report "$FOUND"

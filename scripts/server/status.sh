#!/usr/bin/env bash
# One-screen health dashboard.
# Usage: tx server status          once
#        watch -n 5 tx server status   live

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux

section() { echo; echo "${C_B}== $1 ==${C_N}"; }

section "Device"
echo "Host:    $(whoami)@$(getprop ro.product.model 2>/dev/null || uname -n)   Android $(getprop ro.build.version.release 2>/dev/null || echo '?')"
echo "Uptime:  $(uptime -p 2>/dev/null || uptime | sed 's/.*up \([^,]*\),.*/\1/')"
echo "Load:    $(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"

section "Network"
WIFI_IP=$(local_ip); TS_IP=$(tailscale_ip)
echo "Wi-Fi:     ${WIFI_IP:-${C_Y}not connected${C_N}}"
echo "Tailscale: ${TS_IP:-${C_Y}off${C_N}}"
echo "SSH:       ssh -p $SSH_PORT $(whoami)@${TS_IP:-${WIFI_IP:-<ip>}}"

section "Battery"
if has termux-battery-status; then
    BAT=$(timeout 5 termux-battery-status 2>/dev/null)
    if [ -n "$BAT" ]; then
        PCT=$(echo "$BAT" | grep -o '"percentage": *[0-9]*' | grep -o '[0-9]*$')
        STATUS=$(echo "$BAT" | grep -o '"status": *"[A-Z_]*"' | cut -d'"' -f4)
        TEMP=$(echo "$BAT" | grep -o '"temperature": *[0-9.]*' | grep -o '[0-9.]*$')
        TCOL=$C_G; [ "${TEMP%.*}" -ge "$BATTERY_WARN_TEMP" ] 2>/dev/null && TCOL=$C_R
        echo "Level:   ${PCT}% (${STATUS})"
        echo "Temp:    ${TCOL}${TEMP}°C${C_N}"
    else
        echo "${C_Y}Termux:API app not responding (install it from F-Droid)${C_N}"
    fi
else
    echo "${C_Y}pkg install termux-api for battery info${C_N}"
fi

section "Memory & Disk"
free -h 2>/dev/null | awk 'NR==2{print "RAM:     "$3" used / "$2}'
df -h "$HOME" 2>/dev/null | awk 'NR==2{print "Home:    "$3" used / "$2" ("$5")"}'
[ -d "$HOME/storage/shared" ] && df -h "$HOME/storage/shared" 2>/dev/null | awk 'NR==2{print "Shared:  "$3" used / "$2" ("$5")"}'

section "Services"
if services_available; then
    for d in "$SVDIR"/*/; do
        svc=$(basename "$d")
        if [ -f "$d/down" ]; then echo "  - $svc (disabled)"; continue; fi
        st=$(sv status "$svc" 2>/dev/null | cut -d: -f1)
        if [ "$st" = "run" ]; then echo "  ${C_G}●${C_N} $svc"; else echo "  ${C_R}●${C_N} $svc (${st:-unknown})"; fi
    done
else
    for p in sshd crond nginx cloudflared; do
        if pgrep -x "$p" >/dev/null; then echo "  ${C_G}●${C_N} $p"; else echo "  ${C_R}○${C_N} $p"; fi
    done
    echo "  ${C_Y}(run 'tx server setup' for auto-restarting services)${C_N}"
fi

section "Listening ports"
if has ss; then
    ss -tlnp 2>/dev/null | awk 'NR>1{p=$4; sub(/.*:/,"",p); n=$6; gsub(/.*\(\("|".*/,"",n); print p" "(n?n:"?")}' \
        | sort -un | awk '{printf "  %-6s %s\n", $1, $2}'
else
    netstat -tln 2>/dev/null | awk '/LISTEN/{print "  "$4}' | sort -u
fi

section "Locks (tasks running now)"
shopt -s nullglob; locks=("$STATE_DIR"/*.lock)
if [ ${#locks[@]} -eq 0 ]; then echo "  none"; else
    for l in "${locks[@]}"; do echo "  $(basename "$l" .lock) (PID $(cat "$l/pid" 2>/dev/null))"; done
fi
echo

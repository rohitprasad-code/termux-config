#!/usr/bin/env bash

# One-screen health dashboard for the Termux server.
# Usage: ./termux-status.sh          (run once)
#        watch -n 5 ./termux-status.sh   (live refresh, needs: pkg install procps)

B=$'\e[1m'; G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; N=$'\e[0m'

section() { echo; echo "${B}== $1 ==${N}"; }

section "Device"
echo "Host:    $(whoami)@$(uname -n)   Android $(getprop ro.build.version.release 2>/dev/null || echo '?')"
echo "Uptime:  $(uptime 2>/dev/null | sed 's/.*up \([^,]*\),.*/\1/')"
echo "Load:    $(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"

section "Network"
WIFI_IP=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n 1)
TS_IP=$(ip -4 addr 2>/dev/null | awk '/inet 100\./{print $2}' | cut -d/ -f1 | head -n 1)
echo "Wi-Fi:     ${WIFI_IP:-${Y}not connected${N}}"
[ -n "$TS_IP" ] && echo "Tailscale: $TS_IP"

section "Battery"
if command -v termux-battery-status >/dev/null 2>&1; then
    BAT=$(timeout 5 termux-battery-status 2>/dev/null)
    if [ -n "$BAT" ]; then
        PCT=$(echo "$BAT" | grep -o '"percentage": *[0-9]*' | grep -o '[0-9]*$')
        STATUS=$(echo "$BAT" | grep -o '"status": *"[A-Z_]*"' | cut -d'"' -f4)
        TEMP=$(echo "$BAT" | grep -o '"temperature": *[0-9.]*' | grep -o '[0-9.]*$')
        TCOL=$G; [ "${TEMP%.*}" -ge 40 ] 2>/dev/null && TCOL=$R
        echo "Level:   ${PCT}% (${STATUS})"
        echo "Temp:    ${TCOL}${TEMP}°C${N}"
    else
        echo "${Y}Termux:API app not responding${N}"
    fi
else
    echo "${Y}Install termux-api for battery info${N}"
fi

section "Memory & Disk"
free -h 2>/dev/null | awk 'NR==2{print "RAM:     "$3" used / "$2}'
df -h "$HOME" 2>/dev/null | awk 'NR==2{print "Home:    "$3" used / "$2" ("$5")"}'
[ -d "$HOME/storage/shared" ] && df -h "$HOME/storage/shared" 2>/dev/null | awk 'NR==2{print "Shared:  "$3" used / "$2" ("$5")"}'

section "Services"
SVDIR="${SVDIR:-$PREFIX/var/service}"
if [ -d "$SVDIR" ] && command -v sv >/dev/null 2>&1; then
    for d in "$SVDIR"/*/; do
        svc=$(basename "$d")
        [ -f "$d/down" ] && { echo "  - $svc (disabled)"; continue; }
        if sv status "$svc" 2>/dev/null | grep -q '^run:'; then
            echo "  ${G}●${N} $svc"
        else
            echo "  ${R}●${N} $svc ($(sv status "$svc" 2>/dev/null | cut -d: -f1))"
        fi
    done
else
    for p in sshd crond nginx cloudflared; do
        pgrep -x "$p" >/dev/null && echo "  ${G}●${N} $p" || echo "  ${R}○${N} $p"
    done
fi

section "Listening ports"
if command -v ss >/dev/null 2>&1; then
    ss -tln 2>/dev/null | awk 'NR>1{print "  "$4}' | sort -u
else
    netstat -tln 2>/dev/null | awk '/LISTEN/{print "  "$4}' | sort -u
fi

section "Wake lock"
if dumpsys power 2>/dev/null | grep -qi termux; then
    echo "  ${G}held${N}"
else
    echo "  ${Y}unknown — run termux-wake-lock if not already${N}"
fi
echo

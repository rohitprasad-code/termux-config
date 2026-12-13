#!/usr/bin/env bash
# Live dashboard of the phone: battery, temperature, memory, storage, network,
# services, apps (with their URLs) and the watchdog. Refreshes until you press q.
#
# Usage: tx dash [--once] [seconds]
#   On the Mac it opens one SSH session to the phone (PHONE_HOST) and runs there.
#   --once     print a single snapshot and exit
#   seconds    refresh interval (default 3)

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

ONCE=0 INTERVAL=3 LOCAL=0 ARGS=()
for a in "$@"; do
    case "$a" in
        --once) ONCE=1; ARGS+=("$a") ;;
        --local) LOCAL=1 ;;
        -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -ge 1 ] || die "Interval must be a whole number of seconds"
           INTERVAL="$a"; ARGS+=("$a") ;;
    esac
done

# On the Mac: run the dashboard on the phone through one SSH session
if ! is_termux && [ "$LOCAL" = 0 ]; then
    phone_reach
    tflag=-t; [ "$ONCE" = 1 ] && tflag=-T
    exec ssh $tflag -o ConnectTimeout=8 "$PHONE_HOST" "tx dash --local ${ARGS[*]}"
fi

# Colors work over ssh -t; keep them even when stdout isn't detected as a tty
if [ "$ONCE" = 0 ] || [ -t 1 ]; then
    C_B=$'\e[1m'; C_G=$'\e[32m'; C_R=$'\e[31m'; C_Y=$'\e[33m'; C_D=$'\e[2m'; C_N=$'\e[0m'
else
    C_D=""
fi

dur() {  # seconds -> 3d 4h / 5h 2m / 7m
    local s="${1:-0}"
    if [ "$s" -ge 86400 ]; then echo "$((s/86400))d $((s%86400/3600))h"
    elif [ "$s" -ge 3600 ]; then echo "$((s/3600))h $((s%3600/60))m"
    else echo "$((s/60))m"; fi
}

bar() {  # percent -> [#####-----] colored by level (high = bad unless $2=inv)
    local p="${1:-0}" n i out="" col="$C_G"
    if [ "${2:-}" = inv ]; then { [ "$p" -le 20 ] && col="$C_R"; } || { [ "$p" -le 40 ] && col="$C_Y"; }
    else { [ "$p" -ge 90 ] && col="$C_R"; } || { [ "$p" -ge 75 ] && col="$C_Y"; }; fi
    n=$((p / 10))
    for i in 1 2 3 4 5 6 7 8 9 10; do if [ "$i" -le "$n" ]; then out+="#"; else out+="-"; fi; done
    echo "${col}[${out}]${C_N} ${p}%"
}

json_val() { sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",}]*\).*/\1/p" | head -1; }

render() {
    local model up mem_t mem_a mem_p bat temp bstat used ip ts d svc st secs line

    model=$(getprop ro.product.model 2>/dev/null); [ -n "$model" ] || model=$(uname -n)
    up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    echo "${C_B}$model${C_N}  ${C_D}Android $(getprop ro.build.version.release 2>/dev/null || echo ?)  up $(dur "${up:-0}")  $(date '+%H:%M:%S')${C_N}"
    echo

    echo "${C_B}System${C_N}"
    if [ -r /proc/loadavg ]; then
        printf '  %-10s %s  %s\n' "Load" "$(cut -d' ' -f1-3 /proc/loadavg)" "${C_D}($(nproc 2>/dev/null || echo ?) cores)${C_N}"
    fi
    if [ -r /proc/meminfo ]; then
        mem_t=$(awk '/^MemTotal/ {print $2}' /proc/meminfo); mem_a=$(awk '/^MemAvailable/ {print $2}' /proc/meminfo)
        if [ -n "$mem_t" ] && [ -n "$mem_a" ]; then
            mem_p=$(( (mem_t - mem_a) * 100 / mem_t ))
            printf '  %-10s %s  %s\n' "Memory" "$(bar "$mem_p")" "${C_D}$(( (mem_t-mem_a)/1024 )) / $((mem_t/1024)) MB${C_N}"
        fi
    fi
    used=$(df -P "$HOME" 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')
    [ -n "$used" ] && printf '  %-10s %s  %s\n' "Storage" "$(bar "$used")" "${C_D}$(df -h "$HOME" | awk 'NR==2 {print $4" free"}')${C_N}"
    if has termux-battery-status; then
        bat=$(timeout 4 termux-battery-status 2>/dev/null)
        if [ -n "$bat" ]; then
            temp=$(echo "$bat" | json_val temperature | cut -d. -f1)
            bstat=$(echo "$bat" | json_val status | tr '[:upper:]' '[:lower:]')
            local tcol="$C_G"; [ "${temp:-0}" -ge "$BATTERY_WARN_TEMP" ] && tcol="$C_R"
            printf '  %-10s %s  %s\n' "Battery" "$(bar "$(echo "$bat" | json_val percentage)" inv)" "${tcol}${temp}°C${C_N} ${C_D}${bstat}${C_N}"
        fi
    fi
    echo

    echo "${C_B}Network${C_N}"
    ip=$(local_ip); ts=$(tailscale_ip)
    printf '  %-10s %s\n' "Wi-Fi" "${ip:-${C_R}offline${C_N}}"
    [ -n "$ts" ] && printf '  %-10s %s\n' "Tailscale" "$ts"
    printf '  %-10s %s\n' "SSH" "port $SSH_PORT $(port_in_use "$SSH_PORT" && echo "${C_G}listening${C_N}" || echo "${C_R}not listening${C_N}")"
    echo

    echo "${C_B}Services${C_N}"
    if services_available; then
        for d in "$SVDIR"/*/; do
            [ -d "$d" ] || continue
            svc=$(basename "$d")
            case "$svc" in tx-app-*) continue ;; esac   # shown under Apps
            line=$(sv status "$svc" 2>/dev/null); st=${line%%:*}
            secs=$(echo "$line" | sed -n 's/.*) \([0-9]*\)s.*/\1/p')
            if [ "$st" = run ]; then printf '  %s●%s %-22s %s\n' "$C_G" "$C_N" "$svc" "${C_D}up $(dur "${secs:-0}")${C_N}"
            elif [ -f "$d/down" ]; then printf '  %s○%s %-22s %s\n' "$C_D" "$C_N" "$svc" "${C_D}disabled${C_N}"
            else printf '  %s●%s %-22s %s\n' "$C_R" "$C_N" "$svc" "${C_R}${st:-unknown}${C_N}"; fi
        done
    else
        echo "  ${C_Y}service manager not running${C_N} (tx server setup)"
    fi
    echo

    echo "${C_B}Apps${C_N}"
    local found=0 name port cmd
    for d in "$APPS_DIR"/*/; do
        [ -f "$d.tx-app" ] || continue
        found=1; name=$(basename "$d")
        port=$(sed -n 's/^PORT=//p' "$d.tx-app"); cmd=$(sed -n 's/^CMD=//p' "$d.tx-app")
        line=$(sv status "tx-app-$name" 2>/dev/null); st=${line%%:*}
        local hs hcol; hs=$(app_health_status "$name"); hcol="$C_D"
        case "$hs" in ok) hcol="$C_G" ;; failing*|restarted) hcol="$C_Y" ;; esac
        if [ "$st" = run ]; then printf '  %s●%s %-16s %-26s %s%-12s%s %s\n' "$C_G" "$C_N" "$name" "http://${ip:-localhost}:$port" "$hcol" "$hs" "$C_N" "${C_D}$cmd${C_N}"
        else printf '  %s●%s %-16s %-26s %s\n' "$C_R" "$C_N" "$name" "${st:-stopped} :$port" "${C_D}tx app logs $name${C_N}"; fi
    done
    [ "$found" = 1 ] || echo "  ${C_D}none yet: tx push (Mac) or tx app deploy (phone)${C_N}"
    echo

    local pid; pid=$(cat "$STATE_DIR/watchdog.pid" 2>/dev/null)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then echo "${C_B}Watchdog${C_N}  ${C_G}on${C_N}"
    else echo "${C_B}Watchdog${C_N}  ${C_R}off${C_N} (tx watchdog start)"; fi
}

if [ "$ONCE" = 1 ]; then render; exit 0; fi

trap 'printf "\e[?25h"; exit 0' INT TERM
printf '\e[?25l'   # hide cursor while refreshing
while true; do
    frame=$(render)
    printf '\e[H\e[2J%s\n\n%s' "$frame" "${C_D}refresh ${INTERVAL}s · q to quit${C_N}"
    if read -r -s -n 1 -t "$INTERVAL" key && [ "$key" = q ]; then break; fi
done
printf '\e[?25h\n'

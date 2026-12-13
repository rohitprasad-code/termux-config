#!/usr/bin/env bash
# Turns the phone into a quiet, always-on server, from the Mac, over Wireless
# debugging (adb). No root needed, and everything can be undone.
#
# Usage: tx headless [apply|status|undo|pair <ip:port> [code]]
#
# apply:
#   - stops Android 12+ killing Termux's background processes (phantom process killer)
#   - exempts Termux, Termux:Boot and Termux:API from battery optimisation
#   - keeps the phone awake while charging, Wi-Fi on while the screen is off
#   - turns off animations
#   - disables the apps listed in HEADLESS_DISABLE_APPS (pm disable-user, undoable)
# Previous values are saved on the Mac, and `tx headless undo` puts them back.
#
# First time: on the phone open Settings > Developer options > Wireless debugging,
# tap "Pair device with pairing code", then run: tx headless pair <ip:port> <code>

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

TERMUX_PKGS="com.termux com.termux.boot com.termux.api"
# namespace key value
SETTINGS="global stay_on_while_plugged_in 7
global wifi_sleep_policy 2
global window_animation_scale 0
global transition_animation_scale 0
global animator_duration_scale 0
global settings_enable_monitor_phantom_procs false"
PHANTOM_MAX=2147483647

has adb || die "adb not found. Install it: brew install android-platform-tools"

SERIAL=""
a()  { adb -s "$SERIAL" "$@"; }
as() { adb -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'; }

connected() { adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}'; }

pick_device() {
    local list
    list=$(connected)
    if [ -z "$list" ] && [ -n "$ADB_TARGET" ]; then
        adb connect "$ADB_TARGET" >/dev/null 2>&1; list=$(connected)
    fi
    if [ -z "$list" ]; then
        # Wireless debugging advertises itself on the network; connect to it
        local svc
        for svc in $(adb mdns services 2>/dev/null | awk '/_adb-tls-connect/ {print $NF}'); do
            adb connect "$svc" >/dev/null 2>&1
        done
        list=$(connected)
    fi
    if [ -z "$list" ]; then
        cat >&2 <<EOF
✗ No phone found over adb.
  1. On the phone: Settings > Developer options > Wireless debugging (turn on).
  2. First time only: tap "Pair device with pairing code", then run:
       tx headless pair <ip:port shown there> <code>
  3. Run tx headless again. (Same Wi-Fi as the Mac.)
EOF
        exit 1
    fi
    if [ -n "${ADB_SERIAL:-}" ]; then SERIAL="$ADB_SERIAL"
    else
        SERIAL=$(echo "$list" | head -1)
        [ "$(echo "$list" | wc -l)" -gt 1 ] && warn "Several devices; using $SERIAL (set ADB_SERIAL to choose)"
    fi
    ok "Phone: $(as getprop ro.product.model) (Android $(as getprop ro.build.version.release)) via $SERIAL"
}

sdk() { as getprop ro.build.version.sdk; }

prev_file() {
    local id; id=$(as settings get secure android_id); [ -n "$id" ] || id=$(echo "$SERIAL" | tr -c 'a-zA-Z0-9\n' _)
    echo "$(dirname "$TX_USER_CONFIG")/headless-$id.prev"
}

apply() {
    local pf ns key val cur pkg
    pf=$(prev_file)
    mkdir -p "$(dirname "$pf")"
    if [ ! -f "$pf" ]; then
        # Save the original values once, so undo always goes back to the phone's own settings
        while read -r ns key val; do
            echo "$ns $key $(as settings get "$ns" "$key")"
        done <<< "$SETTINGS" > "$pf"
        echo "device_config max_phantom_processes $(as device_config get activity_manager max_phantom_processes)" >> "$pf"
    fi

    info "Background process limits"
    if [ "$(sdk)" -ge 31 ] 2>/dev/null; then
        as device_config set_sync_disabled_for_tests persistent >/dev/null
        as device_config put activity_manager max_phantom_processes "$PHANTOM_MAX" >/dev/null
        ok "Phantom process killer off"
    else
        ok "Android < 12: no phantom process killer"
    fi

    info "Battery optimisation"
    for pkg in $TERMUX_PKGS; do
        as pm path "$pkg" | grep -q package: || { warn "$pkg not installed"; continue; }
        as dumpsys deviceidle whitelist "+$pkg" >/dev/null
        as cmd appops set "$pkg" RUN_ANY_IN_BACKGROUND allow >/dev/null
        as cmd appops set "$pkg" RUN_IN_BACKGROUND allow >/dev/null
        ok "$pkg unrestricted"
    done

    info "System settings"
    while read -r ns key val; do
        as settings put "$ns" "$key" "$val" >/dev/null
        cur=$(as settings get "$ns" "$key")
        if [ "$cur" = "$val" ]; then ok "$key = $val"; else warn "$key: phone kept '$cur'"; fi
    done <<< "$SETTINGS"

    if [ -n "$HEADLESS_DISABLE_APPS" ]; then
        info "Disabling apps"
        for pkg in $HEADLESS_DISABLE_APPS; do
            if as pm disable-user --user 0 "$pkg" | grep -q 'disabled'; then ok "$pkg"
            else warn "$pkg: not found or can't be disabled"; fi
        done
    fi

    echo
    ok "Done. The screen can stay off; manage the phone with: ssh phone"
    echo "  Undo everything: tx headless undo"
}

status() {
    local ns key val cur pkg
    info "Background process limits"
    echo "  max_phantom_processes = $(as device_config get activity_manager max_phantom_processes) (want $PHANTOM_MAX on Android 12+)"
    info "Battery optimisation exemptions"
    local wl; wl=$(as dumpsys deviceidle whitelist)
    for pkg in $TERMUX_PKGS; do
        if echo "$wl" | grep -q ",$pkg,"; then ok "$pkg"; else warn "$pkg not exempt"; fi
    done
    info "System settings"
    while read -r ns key val; do
        cur=$(as settings get "$ns" "$key")
        if [ "$cur" = "$val" ]; then ok "$key = $cur"; else warn "$key = $cur (headless: $val)"; fi
    done <<< "$SETTINGS"
    if [ -n "$HEADLESS_DISABLE_APPS" ]; then
        info "Apps to disable"
        local off; off=$(as pm list packages -d)
        for pkg in $HEADLESS_DISABLE_APPS; do
            if echo "$off" | grep -qx "package:$pkg"; then ok "$pkg disabled"; else warn "$pkg enabled"; fi
        done
    fi
    info "Phone"
    echo "  Battery: $(as dumpsys battery | awk -F': ' '/level/ {l=$2} /temperature/ {t=$2/10} END {print l"%, "t"°C"}')"
    echo "  Memory:  $(as cat /proc/meminfo | awk '/MemTotal/ {t=$2} /MemAvailable/ {a=$2} END {printf "%d MB free of %d MB", a/1024, t/1024}')"
}

undo() {
    local pf ns key val pkg
    pf=$(prev_file)
    info "Restoring settings"
    if [ -f "$pf" ]; then
        while read -r ns key val; do
            if [ "$ns" = device_config ]; then
                if [ "$val" = null ] || [ -z "$val" ]; then as device_config delete activity_manager "$key" >/dev/null
                else as device_config put activity_manager "$key" "$val" >/dev/null; fi
            elif [ "$val" = null ] || [ -z "$val" ]; then as settings delete "$ns" "$key" >/dev/null
            else as settings put "$ns" "$key" "$val" >/dev/null; fi
            ok "$key -> ${val:-default}"
        done < "$pf"
        rm -f "$pf"
    else
        warn "No saved values for this phone; resetting to Android defaults"
        as device_config delete activity_manager max_phantom_processes >/dev/null
        while read -r ns key val; do as settings delete "$ns" "$key" >/dev/null; done <<< "$SETTINGS"
    fi
    as device_config set_sync_disabled_for_tests none >/dev/null

    for pkg in $HEADLESS_DISABLE_APPS; do
        as pm enable "$pkg" >/dev/null && ok "Re-enabled $pkg"
    done
    ok "Undone. Termux stays exempt from battery optimisation (remove in Settings > Apps if you want)."
}

case "${1:-apply}" in
    pair)
        [ -n "${2:-}" ] || die "Usage: tx headless pair <ip:port> [code]"
        adb pair "$2" ${3:+"$3"} || die "Pairing failed. Check the code and port on the phone's pairing screen."
        ok "Paired. Now run: tx headless" ;;
    apply)  pick_device; apply ;;
    status) pick_device; status ;;
    undo)   pick_device; undo ;;
    -h|--help|help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Usage: tx headless [apply|status|undo|pair <ip:port> [code]]" ;;
esac

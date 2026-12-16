#!/usr/bin/env bash
# adb helpers for Mac-side commands that talk to the phone over Wireless
# debugging (tx headless, tx camera). Source after lib/common.sh.

has adb || die "adb not found. Install it: brew install android-platform-tools"

SERIAL=""
a()  { adb -s "$SERIAL" "$@"; }
as() { adb -s "$SERIAL" shell "$@" 2>/dev/null | tr -d '\r'; }
sdk() { as getprop ro.build.version.sdk; }

connected() { adb devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}'; }

# Finds the phone: an already-connected device, ADB_TARGET, or one advertising
# Wireless debugging on the network. Sets SERIAL.
pick_device() {
    local list
    list=$(connected)
    if [ -z "$list" ] && [ -n "$ADB_TARGET" ]; then
        adb connect "$ADB_TARGET" >/dev/null 2>&1; list=$(connected)
    fi
    if [ -z "$list" ]; then
        local svc
        for svc in $(adb mdns services 2>/dev/null | awk '/_adb-tls-connect/ {print $NF}'); do
            adb connect "$svc" >/dev/null 2>&1
        done
        list=$(connected)
    fi
    if [ -z "$list" ]; then
        cat >&2 <<MSG
✗ No phone found over adb.
  1. On the phone: Settings > Developer options > Wireless debugging (turn on).
  2. First time only: tap "Pair device with pairing code", then run:
       tx headless pair <ip:port shown there> <code>
  3. Try again. (Same Wi-Fi as the Mac.)
MSG
        exit 1
    fi
    if [ -n "${ADB_SERIAL:-}" ]; then SERIAL="$ADB_SERIAL"
    else
        SERIAL=$(echo "$list" | head -1)
        [ "$(echo "$list" | wc -l)" -gt 1 ] && warn "Several devices; using $SERIAL (set ADB_SERIAL to choose)"
    fi
    ok "Phone: $(as getprop ro.product.model) (Android $(as getprop ro.build.version.release)) via $SERIAL"
}

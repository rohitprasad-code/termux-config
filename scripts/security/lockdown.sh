#!/usr/bin/env bash
# Locks the phone down: SSH by key only, and everything else private to the phone,
# reached from the Mac through SSH (tx open). Then lists what's still open.
#
# Usage: tx lockdown            apply, then check (phone, or from the Mac)
#        tx lockdown --check    only check, change nothing
#        tx lockdown --undo     make apps and the sensors API reachable on Wi-Fi again
#                               (SSH stays key-only; undo that with: tx ssh harden --undo)
#
# It sets APP_BIND and SENSORS_BIND to 127.0.0.1 in a marked block of your settings
# file and restarts what's running. To let other devices use one app: tx app share <name>

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

MODE=all
case "${1:-}" in
    "") ;;
    --check|--undo) MODE="${1#--}" ;;
    --apply) MODE=apply ;;                     # used by the Mac side
    -h|--help|help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "Unknown option: $1. See: tx lockdown --help" ;;
esac

START="# >>> tx lockdown >>>"; END="# <<< tx lockdown <<<"

# ---------- from the Mac ----------
if ! is_termux && [ -z "${TX_LOCKDOWN_LOCAL:-}" ]; then
    require_mac
    phone_reach
    phone_run "tx lockdown --help" >/dev/null 2>&1 || die "The phone's tx doesn't have lockdown yet. On the phone: tx update"
    # Never share an old connection: each step must prove a new login works
    fresh() { ssh "${PHONE_SSH_OPTS[@]}" -o ControlMaster=no -o ControlPath=none "$PHONE_HOST" "$@"; }
    case "$MODE" in
        undo)  fresh "tx lockdown --undo"; exit ;;
        check) fresh "tx lockdown --check"; exit ;;
    esac
    fresh "tx lockdown --apply"; rc=$?
    [ "$rc" = 0 ] || [ "$rc" = 255 ] || warn "Some steps didn't work; see above."
    up=""
    for _ in 1 2 3 4 5; do fresh true 2>/dev/null && { up=1; break; }; sleep 1; done
    [ -n "$up" ] || die "A new login failed after the change. On the phone, open Termux and run: tx ssh harden --undo"
    ok "A new login with your key works"
    fresh "tx lockdown --check"; exit
fi

# ---------- on the phone ----------
write_settings() {   # write_settings on|off
    local tmp; mkdir -p "$(dirname "$TX_USER_CONFIG")"; touch "$TX_USER_CONFIG"
    tmp=$(mktemp) || die "Couldn't create a temporary file"
    awk -v s="$START" -v e="$END" '$0 == s { skip = 1 } !skip { print } $0 == e { skip = 0 }' "$TX_USER_CONFIG" > "$tmp"
    if [ "$1" = on ]; then
        # End the last line first, if it isn't
        [ -s "$tmp" ] && [ -n "$(tail -c1 "$tmp")" ] && echo >> "$tmp"
        printf '%s\n' "$START" "SENSORS_BIND=127.0.0.1" "APP_BIND=127.0.0.1" "$END" >> "$tmp"
    fi
    cat "$tmp" > "$TX_USER_CONFIG"; rm -f "$tmp"      # keeps a symlink a symlink
}

rebind() {
    local rc=0
    bash "$TX_ROOT/scripts/server/app.sh" rebind || rc=1
    bash "$TX_ROOT/scripts/sensors/sensors.sh" rebind || rc=1
    return $rc
}

apply() {
    local rc=0
    trap '' HUP            # finish even if restarting sshd drops this connection
    info "Making apps and the sensors API private to the phone"
    unset APP_BIND SENSORS_BIND       # the settings file decides from here on
    write_settings on; ok "Settings saved in $TX_USER_CONFIG"
    rebind || rc=1
    info "SSH: key-only login"
    case "$(ssh_login_methods 127.0.0.1 "$SSH_PORT")" in
        ""|*password*|*keyboard-interactive*) bash "$TX_ROOT/scripts/ssh/harden.sh" || rc=1 ;;
        *) ok "Already key-only" ;;
    esac
    return $rc
}

app_on_port() {
    local f
    for f in "$APPS_DIR"/*/.tx-app; do
        [ -f "$f" ] && grep -qx "PORT=$1" "$f" && { basename "$(dirname "$f")"; return 0; }
    done
    return 1
}

check() {
    local issues=0 ip methods p app keys ports range=()
    problem() { warn "$*"; issues=$((issues + 1)); }

    info "SSH"
    methods=$(ssh_login_methods 127.0.0.1 "$SSH_PORT")
    case "$methods" in
        "") problem "Couldn't check SSH on port $SSH_PORT: is sshd running?" ;;
        *password*|*keyboard-interactive*) problem "SSH accepts passwords. Fix: tx lockdown" ;;
        *) ok "Only keys can log in" ;;
    esac
    keys=$(ssh-keygen -lf "$HOME/.ssh/authorized_keys" 2>/dev/null)
    if [ -n "$keys" ]; then
        echo "  Keys that can log in (remove any you don't know from ~/.ssh/authorized_keys):"
        echo "$keys" | sed 's/^/    /'
    fi

    info "Open to other devices"
    ip="${TX_LOCKDOWN_IP:-$(local_ip)}"
    if [ -z "$ip" ]; then problem "No network address found, so open ports weren't checked. Connect to Wi-Fi and run: tx lockdown --check"
    else
        need_pkg python
        # shellcheck disable=SC2206
        range=(${TX_LOCKDOWN_PORTS:-})
        if ! ports=$("$(command -v python || command -v python3)" "$TX_ROOT/scripts/security/open_ports.py" "$ip" "${range[@]}"); then
            problem "The port check failed, so open ports are unknown"
        fi
        for p in $ports; do
            if [ "$p" = "$SSH_PORT" ]; then ok "$p  SSH"
            elif [ "$p" = "$SENSORS_PORT" ]; then problem "$p  camera page and sensors API. Fix: tx lockdown"
            elif [ "$p" = "$(url_port "$SENSORS_STREAM_URL")" ]; then
                problem "$p  the camera app's video. Stop its server when you don't need it, and set a login"
                warn_open_camera
            elif app=$(app_on_port "$p"); then
                if grep -qx "BIND=wifi" "$APPS_DIR/$app/.tx-app"; then ok "$p  app '$app' (you shared it; undo: tx app private $app)"
                else problem "$p  app '$app'. If tx lockdown doesn't close it, the app ignores \$HOST: make it listen on 127.0.0.1"; fi
            else problem "$p  not started by tx: another Android app, Wireless debugging, or a server you ran by hand"; fi
        done
        [ -n "$ports" ] || ok "Nothing"
    fi

    info "Other"
    if pgrep -x cloudflared >/dev/null 2>&1; then warn "A public tunnel is running: anyone on the internet can reach what it points to (tx tunnel list)"
    else ok "No public tunnel running"; fi
    case " $SENSORS_ALLOW " in *" sms_read "*|*" sms_send "*) warn "The sensors API can use SMS. If you don't need that, remove sms_* from SENSORS_ALLOW" ;; esac

    echo
    if [ "$issues" = 0 ]; then ok "Locked down. From the Mac: tx open camera, or tx open <app>"; return 0; fi
    warn "$issues thing(s) to fix, listed above"
    return 1
}

case "$MODE" in
    check) check ;;
    apply) acquire_lock lockdown; apply ;;
    undo)
        acquire_lock lockdown
        unset APP_BIND SENSORS_BIND
        write_settings off; rebind || exit 1
        ok "Apps and the sensors API follow your own settings again (default: open to the Wi-Fi)"
        echo "  SSH is still key-only. To allow passwords again: tx ssh harden --undo" ;;
    all)
        acquire_lock lockdown
        apply || warn "Some steps didn't work; see above."
        echo; load_config; check ;;
esac

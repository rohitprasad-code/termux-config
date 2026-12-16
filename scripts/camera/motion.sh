#!/usr/bin/env bash
# Turns the phone into a motion-alert camera. Every MOTION_INTERVAL seconds it
# takes a photo and compares it with the last one; when enough changes it saves
# the photo, shows a notification with it, and posts it to MOTION_WEBHOOK.
#
# Usage:
#   tx motion start | stop | status | log      (phone; status/log also work from the Mac)
#   tx motion list [YYYY-MM-DD]                saved alert photos
#   tx motion pull [folder]                    (Mac) copy alert photos to the Mac
#                                              (default ~/Pictures/phone-motion)
#
# Tip: get alerts anywhere with ntfy: set MOTION_WEBHOOK=https://ntfy.sh/<secret-topic>
# and subscribe to that topic in the ntfy app. Each photo may play the camera
# shutter sound; put the phone on silent.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

SVC=tx-motion
LOG_DIR="${PREFIX:-}/var/log/sv/$SVC"
[ -n "$MOTION_DIR" ] || MOTION_DIR="$HOME/motion"

on_phone_or_ssh() {   # re-run this command on the phone when called on the Mac
    is_termux && return 0
    phone_reach
    exec ssh -o ConnectTimeout=8 "$PHONE_HOST" "tx motion $(printf '%q ' "$@")"
}

write_service() {
    local sd="$SVDIR/$SVC"
    mkdir -p "$sd/log" "$LOG_DIR"
    {
        echo '#!/data/data/com.termux/files/usr/bin/sh'
        echo '# Managed by termux-config (tx motion)'
        echo 'exec 2>&1'
        printf 'export STATE_DIR=%q MOTION_DIR=%q MOTION_INTERVAL=%q MOTION_THRESHOLD=%q MOTION_CAMERA=%q MOTION_COOLDOWN=%q MOTION_KEEP_DAYS=%q MOTION_WEBHOOK=%q\n' \
            "$STATE_DIR" "$MOTION_DIR" "$MOTION_INTERVAL" "$MOTION_THRESHOLD" "$MOTION_CAMERA" \
            "$MOTION_COOLDOWN" "$MOTION_KEEP_DAYS" "$MOTION_WEBHOOK"
        printf 'exec python %q\n' "$TX_ROOT/scripts/camera/motion.py"
    } > "$sd/run"
    printf '#!/data/data/com.termux/files/usr/bin/sh\nexec svlogd -tt %q\n' "$LOG_DIR" > "$sd/log/run"
    chmod +x "$sd/run" "$sd/log/run"
}

cmd="${1:-status}"; [ $# -gt 0 ] && shift
case "$cmd" in
    start)
        require_termux
        services_available || die "Service manager missing. Run 'tx server setup' first."
        need_pkg python
        python -c 'import PIL' 2>/dev/null || { info "Installing python-pillow"; pkg install -y python-pillow >/dev/null || die "Couldn't install python-pillow"; }
        need_pkg termux-camera-photo termux-api
        write_service
        for _ in 1 2 3 4 5 6; do [ -e "$SVDIR/$SVC/supervise" ] && break; sleep 1; done
        sv-enable "$SVC" >/dev/null 2>&1 || sv up "$SVC" >/dev/null 2>&1
        sv restart "$SVC" >/dev/null 2>&1 || true
        ok "Motion alerts on: camera $MOTION_CAMERA every ${MOTION_INTERVAL}s, alert above ${MOTION_THRESHOLD}% changed"
        echo "  Photos:  $MOTION_DIR (kept $MOTION_KEEP_DAYS days)"
        [ -n "$MOTION_WEBHOOK" ] && echo "  Webhook: $MOTION_WEBHOOK"
        echo "  Log:     tx motion log" ;;
    stop)
        require_termux
        sv-disable "$SVC" >/dev/null 2>&1 || sv down "$SVC" >/dev/null 2>&1 || true
        ok "Motion alerts off" ;;
    status)
        on_phone_or_ssh status
        st=$(sv status "$SVC" 2>/dev/null | cut -d: -f1)
        if [ "$st" = run ]; then ok "Motion alerts on"; else warn "Motion alerts ${st:-off} (tx motion start)"; fi
        n=$(find "$MOTION_DIR" -path "$MOTION_DIR/.work" -prune -o -name '*.jpg' -print 2>/dev/null | wc -l | tr -d ' ')
        echo "  Saved alerts: $n in $MOTION_DIR"
        [ -f "$LOG_DIR/current" ] && { echo "  Recent:"; grep -h 'motion:\|error' "$LOG_DIR/current" | tail -n 3 | sed 's/^/    /'; } ;;
    log)
        on_phone_or_ssh log
        [ -f "$LOG_DIR/current" ] || die "No log yet"
        tail -n 30 "$LOG_DIR/current" ;;
    list)
        on_phone_or_ssh list "$@"
        if [ -n "${1:-}" ]; then ls -1 "$MOTION_DIR/$1" 2>/dev/null || die "No photos for $1"
        else
            found=0
            for d in "$MOTION_DIR"/????-??-??; do
                [ -d "$d" ] || continue; found=1
                printf '  %s  %s photos\n' "$(basename "$d")" "$(find "$d" -name '*.jpg' | wc -l | tr -d ' ')"
            done
            [ "$found" = 1 ] || echo "  No motion photos yet."
        fi ;;
    pull)
        is_termux && die "Run tx motion pull on the Mac"
        dest="${1:-$HOME/Pictures/phone-motion}"
        phone_reach
        has rsync || die "rsync not found on the Mac"
        src=$(phone_run "tx motion where") && [ -n "$src" ] || die "The phone's tx is too old. On the phone: tx update"
        mkdir -p "$dest"
        rsync -a --exclude=.work -e "ssh ${PHONE_SSH_OPTS[*]}" "$PHONE_HOST:$src/" "$dest/" || die "Copying failed"
        ok "Copied to $dest"
        open "$dest" 2>/dev/null || true ;;
    where) echo "$MOTION_DIR" ;;
    -h|--help|help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Unknown: tx motion $cmd. See: tx motion help" ;;
esac

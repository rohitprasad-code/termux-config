#!/usr/bin/env bash
# Turns the phone into a motion-alert camera. Every MOTION_INTERVAL seconds it
# takes a photo and compares it with the last one; when enough changes it saves
# the photo, shows a notification with it, and posts it to MOTION_WEBHOOK.
#
# Usage:
#   tx motion start [--video|--photo]          (phone) --video: record a clip of each movement
#   tx motion stop | status | log              (status/log also work from the Mac)
#   tx motion list [YYYY-MM-DD]                saved alert photos and clips
#   tx motion pull [folder]                    (Mac) copy alert photos and clips to the Mac
#                                              (default ~/Pictures/phone-motion)
#
# --video watches the IP Webcam app's live video (start its server on port 8090) and
# saves an MP4 that begins a few seconds before the movement. While that app runs,
# single photos (tx sensors, timelapse) usually can't use the camera.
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
        printf 'export STATE_DIR=%q MOTION_DIR=%q MOTION_INTERVAL=%q MOTION_THRESHOLD=%q MOTION_CAMERA=%q MOTION_COOLDOWN=%q MOTION_KEEP_DAYS=%q MOTION_WEBHOOK=%q MOTION_MAX_MB=%q\n' \
            "$STATE_DIR" "$MOTION_DIR" "$MOTION_INTERVAL" "$MOTION_THRESHOLD" "$MOTION_CAMERA" \
            "$MOTION_COOLDOWN" "$MOTION_KEEP_DAYS" "$MOTION_WEBHOOK" "$MOTION_MAX_MB"
        printf 'export MOTION_VIDEO=%q SENSORS_STREAM_URL=%q MOTION_CLIP_BEFORE=%q MOTION_CLIP_AFTER=%q MOTION_CLIP_MAX=%q\n' \
            "$MOTION_VIDEO" "$SENSORS_STREAM_URL" "$MOTION_CLIP_BEFORE" "$MOTION_CLIP_AFTER" "$MOTION_CLIP_MAX"
        printf 'exec python %q\n' "$TX_ROOT/scripts/camera/motion.py"
    } > "$sd/run"
    printf '#!/data/data/com.termux/files/usr/bin/sh\nexec svlogd -tt %q\n' "$LOG_DIR" > "$sd/log/run"
    chmod 700 "$sd/run"; chmod +x "$sd/log/run"      # run can hold the camera login
}

cmd="${1:-status}"; [ $# -gt 0 ] && shift
case "$cmd" in
    start)
        case "${1:-}" in
            "") ;;
            --video) MOTION_VIDEO=on ;;
            --photo) MOTION_VIDEO=off ;;
            *) die "Usage: tx motion start [--video|--photo]" ;;
        esac
        require_termux
        services_available || die "Service manager missing. Run 'tx server setup' first."
        need_pkg python
        python -c 'import PIL' 2>/dev/null || { info "Installing python-pillow"; pkg install -y python-pillow >/dev/null || die "Couldn't install python-pillow"; }
        need_pkg termux-camera-photo termux-api
        [ "$MOTION_VIDEO" != on ] || need_pkg ffmpeg
        write_service
        for _ in 1 2 3 4 5 6; do [ -e "$SVDIR/$SVC/supervise" ] && break; sleep 1; done
        sv-enable "$SVC" >/dev/null 2>&1 || sv up "$SVC" >/dev/null 2>&1
        sv restart "$SVC" >/dev/null 2>&1 || true
        if [ "$MOTION_VIDEO" = on ]; then
            ok "Recording on motion: clips of up to ${MOTION_CLIP_MAX}s when more than ${MOTION_THRESHOLD}% changes"
            curl -s -o /dev/null -m 3 -r 0-0 "$SENSORS_STREAM_URL"; rc=$?
            # 28 = still streaming when the time ran out, which is what a video does
            [ "$rc" = 0 ] || [ "$rc" = 28 ] || warn "No video at $(hide_login "$SENSORS_STREAM_URL") yet. Start the IP Webcam app's server on port 8090."
            warn_open_camera
        else
            ok "Motion alerts on: camera $MOTION_CAMERA every ${MOTION_INTERVAL}s, alert above ${MOTION_THRESHOLD}% changed"
        fi
        echo "  Saved:   $MOTION_DIR (kept $MOTION_KEEP_DAYS days, up to $MOTION_MAX_MB MB)"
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
        c=$(find "$MOTION_DIR" -path "$MOTION_DIR/.work" -prune -o -name '*.mp4' -print 2>/dev/null | wc -l | tr -d ' ')
        echo "  Saved alerts: $n photos, $c clips in $MOTION_DIR"
        [ -f "$LOG_DIR/current" ] && { echo "  Recent:"; grep -h 'motion:\|clip:\|error' "$LOG_DIR/current" | tail -n 3 | sed 's/^/    /'; } ;;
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
                printf '  %s  %s photos, %s clips\n' "$(basename "$d")" \
                    "$(find "$d" -name '*.jpg' | wc -l | tr -d ' ')" "$(find "$d" -name '*.mp4' | wc -l | tr -d ' ')"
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
    -h|--help|help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Unknown: tx motion $cmd. See: tx motion help" ;;
esac

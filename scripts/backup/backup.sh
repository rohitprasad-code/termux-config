#!/usr/bin/env bash
# Backs up the phone to the Mac, and restores it. Runs on the MAC.
#
# Usage:
#   tx backup now                     take a snapshot now
#   tx backup list                    show snapshots
#   tx backup restore [snap] [--yes]  copy a snapshot back to the phone (default: latest)
#   tx backup schedule [HH:MM]        run `tx backup now` nightly (default: BACKUP_TIME, 02:30)
#   tx backup unschedule              stop the nightly run
#   tx backup status                  schedule, last snapshot, recent log
#
# What's saved: BACKUP_PATHS on the phone (SSH keys and config, tx settings and
# package lists, Termux settings and boot scripts, tunnel tokens, shell history),
# plus any folders you add there. Snapshots go to BACKUP_DEST (~/Backups/termux),
# one folder per run. Unchanged files are hard-linked to the previous snapshot, so
# each extra night costs only what changed. The newest BACKUP_KEEP (14) are kept.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

TERMUX_FILES="${TX_TERMUX_FILES:-/data/data/com.termux/files}"   # overridable for tests
LABEL="com.termux-config.backup"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/termux-config-backup.log"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8)

usage() { sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

notify() {   # macOS notification; harmless if it can't show
    osascript -e "display notification \"$1\" with title \"Termux backup\"" >/dev/null 2>&1 || true
}

fail() { notify "Failed: $1"; die "$1"; }

not_on_phone() { is_termux && die "Run tx backup on the Mac (it pulls from the phone)."; return 0; }

phone() { ssh "${SSH_OPTS[@]}" "$BACKUP_HOST" "$@"; }

reach_phone() {
    phone true 2>/dev/null && return 0
    warn "Can't reach '$BACKUP_HOST'. Looking for the phone on the network..."
    "$TX_ROOT/scripts/ssh/connect.sh" "$BACKUP_HOST" >/dev/null 2>&1 || true
    phone true 2>/dev/null && { ok "Found it again"; return 0; }
    fail "Can't reach the phone ('$BACKUP_HOST'). Is Termux open, and is it on the same Wi-Fi or on Tailscale? Try: tx connect"
}

ensure_remote_rsync() {
    phone 'command -v rsync >/dev/null || pkg install -y rsync >/dev/null 2>&1; command -v rsync >/dev/null' \
        || fail "rsync isn't installed on the phone and couldn't be installed. On the phone: pkg install rsync"
}

exclude_args() {
    local e; EXCLUDES=()
    set -f; for e in $BACKUP_EXCLUDE; do EXCLUDES+=(--exclude="$e"); done; set +f
}

latest_snapshot() { list_snapshots "$BACKUP_DEST" | tail -n 1; }

# ---------------------------------------------------------------- now
cmd_now() {
    not_on_phone
    acquire_lock backup
    # Snapshots hold private keys and tokens: keep them to this user
    [ -d "$BACKUP_DEST" ] || { mkdir -p "$BACKUP_DEST" && chmod 700 "$BACKUP_DEST"; }
    echo "[$(date '+%F %T')] backup starting"

    reach_phone
    ensure_remote_rsync
    phone 'tx pkg backup >/dev/null 2>&1' || warn "Couldn't refresh the package list on the phone (using the last one)"

    # Only ask rsync for paths that exist (missing ones would fail the run)
    local quoted; quoted=$(printf "'%s' " $BACKUP_PATHS)
    local paths; paths=$(phone "cd '$TERMUX_FILES' && for p in $quoted; do [ -e \"\$p\" ] && echo \"\$p\"; done")
    [ -z "$paths" ] && fail "None of BACKUP_PATHS exist on the phone"

    local name snap partial prev p parent
    name=$(date +%Y-%m-%d_%H%M%S)
    snap="$BACKUP_DEST/$name"; partial="$snap.partial"
    prev=$(latest_snapshot)
    rm -rf "$partial"; mkdir -p "$partial"; chmod 700 "$partial"
    exclude_args

    info "Copying from $BACKUP_HOST${prev:+ (unchanged files linked to $prev)}"
    while read -r p; do
        parent=$(dirname "$p"); mkdir -p "$partial/$parent"
        local link=()
        [ -n "$prev" ] && [ -d "$BACKUP_DEST/$prev/$parent" ] && link=(--link-dest="$BACKUP_DEST/$prev/$parent")
        if rsync -a --delete "${EXCLUDES[@]}" "${link[@]}" -e "ssh ${SSH_OPTS[*]}" \
                "$BACKUP_HOST:$TERMUX_FILES/$p" "$partial/$parent/"; then
            ok "$p"
        else
            rm -rf "$partial"; fail "Copying $p failed; no snapshot saved"
        fi
    done <<< "$paths"

    {
        echo "date=$(date '+%F %T')"
        echo "host=$BACKUP_HOST"
        echo "phone=$(phone 'getprop ro.product.model' 2>/dev/null)"
        echo "user=$(phone whoami 2>/dev/null)"
        echo "paths=$(echo "$paths" | tr '\n' ' ')"
    } > "$partial/MANIFEST"

    mv "$partial" "$snap"
    ln -sfn "$name" "$BACKUP_DEST/latest"
    local pruned; pruned=$(prune_snapshots "$BACKUP_DEST" "$BACKUP_KEEP")
    [ -n "$pruned" ] && ok "Removed old snapshots: $(echo "$pruned" | tr '\n' ' ')"

    ok "Snapshot $name saved in $BACKUP_DEST ($(du -sh "$snap" | cut -f1))"
    echo "[$(date '+%F %T')] backup finished: $name"
}

# ---------------------------------------------------------------- list
cmd_list() {
    local snaps; snaps=$(list_snapshots "$BACKUP_DEST")
    if [ -z "$snaps" ]; then echo "No snapshots in $BACKUP_DEST yet. Take one: tx backup now"; return; fi
    info "Snapshots in $BACKUP_DEST (newest last)"
    local s latest; latest=$(latest_snapshot)
    while read -r s; do
        printf '  %s  %6s%s\n' "$s" "$(du -sh "$BACKUP_DEST/$s" | cut -f1)" "$([ "$s" = "$latest" ] && echo '  (latest)')"
    done <<< "$snaps"
    echo "  Sizes count shared (hard-linked) files in each snapshot; real disk use: $(du -sh "$BACKUP_DEST" | cut -f1)"
}

# ---------------------------------------------------------------- restore
cmd_restore() {
    not_on_phone
    local name="" yes=0 a
    for a in "$@"; do case "$a" in --yes|-y) yes=1 ;; *) name="$a" ;; esac; done
    [ -z "$name" ] && name=$(latest_snapshot)
    [ -z "$name" ] && die "No snapshots in $BACKUP_DEST. Take one first: tx backup now"
    local snap="$BACKUP_DEST/$name"
    [ -d "$snap" ] || die "No snapshot '$name'. See: tx backup list"
    acquire_lock backup

    local paths; paths=$(sed -n 's/^paths=//p' "$snap/MANIFEST" 2>/dev/null)
    [ -z "$paths" ] && die "$snap has no MANIFEST; is it a tx backup snapshot?"

    info "Restore snapshot $name to '$BACKUP_HOST'"
    echo "  These paths on the phone will be overwritten with the saved copies"
    echo "  (other files on the phone are left alone):"
    for p in $paths; do echo "    $TERMUX_FILES/$p"; done
    if [ "$yes" != 1 ]; then
        local reply; read -r -p "Continue? [y/N] " reply || reply=""
        [[ "$reply" =~ ^[Yy] ]] || die "Cancelled; nothing changed."
    fi

    reach_phone
    ensure_remote_rsync
    exclude_args
    for p in $paths; do
        [ -e "$snap/$p" ] || continue
        if rsync -a "${EXCLUDES[@]}" -e "ssh ${SSH_OPTS[*]}" "$snap/$p" "$BACKUP_HOST:$TERMUX_FILES/$(dirname "$p")/"; then
            ok "$p"
        else
            warn "$p failed"
        fi
    done
    phone 'chmod 700 ~/.ssh 2>/dev/null; chmod 600 ~/.ssh/authorized_keys ~/.ssh/id_* 2>/dev/null; chmod 644 ~/.ssh/*.pub 2>/dev/null; true'

    info "Reinstalling packages from the saved list (can take a while)"
    phone 'tx pkg restore' || warn "Package restore had problems; run 'tx pkg restore' on the phone to retry"

    cat <<EOF

${C_B}Restore copied. Finish on the phone:${C_N}
  tx setup all        re-link dotfiles, re-enable services and start-on-boot
  then restart Termux, and check with: tx doctor
EOF
}

# ---------------------------------------------------------------- schedule
cmd_schedule() {
    require_mac
    local t="${1:-$BACKUP_TIME}"
    [[ "$t" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]] || die "Time must be HH:MM (24h), e.g. 02:30"
    local hour=$((10#${BASH_REMATCH[1]})) minute=$((10#${BASH_REMATCH[2]}))

    mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOG")"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$TX_ROOT/tx</string>
        <string>backup</string>
        <string>now</string>
    </array>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key><integer>$hour</integer>
        <key>Minute</key><integer>$minute</integer>
    </dict>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
    plutil -lint "$PLIST" >/dev/null || die "Generated plist is invalid: $PLIST"
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST" || die "launchctl couldn't load $PLIST"
    ok "Nightly backup scheduled at $(printf '%02d:%02d' "$hour" "$minute")"
    echo "  If the Mac is asleep then, it runs when the Mac wakes."
    echo "  Log: $LOG"
}

cmd_unschedule() {
    require_mac
    launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    ok "Nightly backup turned off"
}

cmd_status() {
    require_mac
    if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
        local h m
        h=$(plutil -extract StartCalendarInterval.Hour raw "$PLIST" 2>/dev/null)
        m=$(plutil -extract StartCalendarInterval.Minute raw "$PLIST" 2>/dev/null)
        ok "Scheduled nightly at $(printf '%02d:%02d' "$h" "$m")"
    else
        warn "Not scheduled. Turn on: tx backup schedule"
    fi
    local latest; latest=$(latest_snapshot)
    if [ -n "$latest" ]; then ok "Latest snapshot: $latest"; else warn "No snapshots yet"; fi
    if [ -f "$LOG" ]; then echo; echo "Recent log ($LOG):"; tail -n 5 "$LOG" | sed 's/^/  /'; fi
}

case "${1:-}" in
    now)        shift; cmd_now "$@" ;;
    list|ls)    shift; cmd_list "$@" ;;
    restore)    shift; cmd_restore "$@" ;;
    schedule)   shift; cmd_schedule "$@" ;;
    unschedule) shift; cmd_unschedule "$@" ;;
    status)     shift; cmd_status "$@" ;;
    ""|help|-h|--help) usage 0 ;;
    *) warn "Unknown option '$1'"; usage 1 ;;
esac

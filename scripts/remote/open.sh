#!/usr/bin/env bash
# Run on the MAC. Opens a page from the phone in the browser through SSH, so it's
# encrypted and works even when the phone keeps it private (tx lockdown).
#
# Usage: tx open camera       the camera page
#        tx open <app>        an app deployed with tx app / tx push
#        tx open <port>       any other port on the phone
# Stays connected until Ctrl+C.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

TARGET="${1:-}"
case "$TARGET" in ""|-h|--help|help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
[[ "$TARGET" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "Usage: tx open camera | <app> | <port>"
require_mac
phone_reach

URL_PATH=/
if [[ "$TARGET" =~ ^[0-9]+$ ]]; then PORT="$TARGET"
elif [ "$TARGET" = camera ]; then PORT=$(phone_run "tx sensors port"); URL_PATH=/camera
else PORT=$(phone_run "tx app port $TARGET") || die "Couldn't find app '$TARGET' on the phone. See: ssh $PHONE_HOST tx app list"; fi
[[ "$PORT" =~ ^[0-9]+$ ]] || die "Couldn't get the port from the phone. On the phone: tx update"

LOCAL="$PORT"
{ [ "$LOCAL" -ge 1024 ] && ! port_in_use "$LOCAL"; } || LOCAL=$(free_port 18000) || exit 1
URL="http://localhost:$LOCAL$URL_PATH"
info "$URL  (Ctrl+C to stop)"
# shellcheck disable=SC2030
( for _ in $(seq 1 50); do port_in_use "$LOCAL" && { open "$URL"; exit; }; sleep 0.2; done ) &
exec ssh -N "${PHONE_SSH_OPTS[@]}" -o ControlMaster=no -o ControlPath=none -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=15 -L "127.0.0.1:$LOCAL:127.0.0.1:$PORT" "$PHONE_HOST"

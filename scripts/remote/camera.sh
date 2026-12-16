#!/usr/bin/env bash
# Live video from the phone's camera on the Mac, through scrcpy over Wireless
# debugging (the same adb connection as tx headless). No app on the phone.
#
# Usage: tx camera [back|front|external] [options] [-- extra scrcpy options]
#   --record FILE     also save the video (.mp4 or .mkv)
#   --no-view         record without opening a window (Ctrl+C to stop)
#   --size N          longest side in pixels, e.g. 1280 (default: camera's best)
#   --fps N           frames per second, e.g. 30 or 60
#   --audio           include the phone's microphone (Android 11+)
#   --list            list the phone's cameras and their sizes
#
# Needs Android 12+ and scrcpy 2.2+ (brew install scrcpy).
# While the window is open: Cmd+Q or close it to stop.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
is_termux && die "Run tx camera on the Mac: it shows the phone's camera there."

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; }

FACING=back RECORD="" VIEW=1 SIZE="" FPS="" AUDIO=0 LIST=0 EXTRA=()
while [ $# -gt 0 ]; do
    case "$1" in
        back|front|external) FACING="$1"; shift ;;
        --record) [ -n "${2:-}" ] || die "--record needs a file name"; RECORD="$2"; shift 2 ;;
        --no-view) VIEW=0; shift ;;
        --size) [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--size needs a number of pixels"; SIZE="$2"; shift 2 ;;
        --fps)  [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--fps needs a number"; FPS="$2"; shift 2 ;;
        --audio) AUDIO=1; shift ;;
        --list) LIST=1; shift ;;
        -h|--help) usage; exit 0 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) die "Unknown option: $1 (see: tx camera --help)" ;;
    esac
done
[ "$VIEW" = 0 ] && [ -z "$RECORD" ] && die "--no-view needs --record FILE (otherwise there's nothing to see)"
if [ -n "$RECORD" ]; then
    case "$RECORD" in *.mp4|*.mkv) ;; *) die "--record file must end in .mp4 or .mkv" ;; esac
    [ -d "$(dirname "$RECORD")" ] || die "Folder doesn't exist: $(dirname "$RECORD")"
fi

has scrcpy || die "scrcpy not found. Install it: brew install scrcpy"
ver=$(scrcpy --version 2>/dev/null | sed -n '1s/^scrcpy \([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p')
if [ -n "$ver" ]; then
    set -- $ver
    if [ "$1" -lt 2 ] || { [ "$1" -eq 2 ] && [ "$2" -lt 2 ]; }; then
        die "scrcpy $1.$2 is too old for camera video (needs 2.2+): brew upgrade scrcpy"
    fi
fi

# shellcheck source=../../lib/adb.sh
. "$TX_ROOT/lib/adb.sh"
pick_device
s=$(sdk)
[ -n "$s" ] && [ "$s" -lt 31 ] && die "Camera video needs Android 12 or newer (this phone is SDK $s)."

if [ "$LIST" = 1 ]; then
    exec scrcpy -s "$SERIAL" --list-camera-sizes
fi

ARGS=(-s "$SERIAL" --video-source=camera "--camera-facing=$FACING" --window-title="Phone camera ($FACING)")
[ "$AUDIO" = 1 ] || ARGS+=(--no-audio)
[ -n "$SIZE" ] && ARGS+=("--max-size=$SIZE")
[ -n "$FPS" ] && ARGS+=("--camera-fps=$FPS")
[ -n "$RECORD" ] && ARGS+=("--record=$RECORD")
[ "$VIEW" = 0 ] && ARGS+=(--no-window)
ARGS+=("${EXTRA[@]}")

info "Opening the $FACING camera${RECORD:+, recording to $RECORD}"
[ "$VIEW" = 0 ] && echo "  Recording without a window. Ctrl+C to stop."
exec scrcpy "${ARGS[@]}"

#!/usr/bin/env bash
# Timelapse with the phone's camera: a photo every N seconds, then an MP4.
#
# Usage:
#   tx timelapse start <name> --every 10s [--for 2h] [--camera 0|1]
#   tx timelapse stop <name>
#   tx timelapse list
#   tx timelapse make <name> [--fps 24]     build <name>.mp4 with ffmpeg
#   tx timelapse pull <name> [folder]       (Mac) copy the video to the Mac
# Durations: 30s, 5m, 2h, 1d. Runs in the background; stops itself after --for.
# Uses the camera in turns with motion alerts, so both can run at once.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

ROOT_DIR="${TIMELAPSE_DIR:-$HOME/timelapse}"

secs() {   # 10s / 5m / 2h / 1d / 90 -> seconds
    local v="$1" n u
    [[ "$v" =~ ^([0-9]+)([smhd]?)$ ]] || die "Bad duration '$v' (use e.g. 30s, 5m, 2h, 1d)"
    n="${BASH_REMATCH[1]}"; u="${BASH_REMATCH[2]}"
    case "$u" in m) n=$((n*60)) ;; h) n=$((n*3600)) ;; d) n=$((n*86400)) ;; esac
    echo "$n"
}
valid() { [[ "${1:-}" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "Name must be lowercase letters, digits or '-'"; }
pid_of() { local p; p=$(cat "$ROOT_DIR/$1/.pid" 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo "$p"; }
frames() { find "$ROOT_DIR/$1/frames" -name '*.jpg' 2>/dev/null | wc -l | tr -d ' '; }

cmd="${1:-list}"; [ $# -gt 0 ] && shift
if ! is_termux && [ "$cmd" != pull ] && [ -z "${TX_TIMELAPSE_LOCAL:-}" ]; then
    phone_reach
    exec ssh -o ConnectTimeout=8 "$PHONE_HOST" "tx timelapse $cmd $(printf '%q ' "$@")"
fi

case "$cmd" in
    start)
        name="${1:-}"; valid "$name"; shift
        every="" dur=0 cam=0
        while [ $# -gt 0 ]; do
            case "$1" in
                --every) every=$(secs "${2:-}") || exit 1; shift 2 ;;
                --for) dur=$(secs "${2:-}") || exit 1; shift 2 ;;
                --camera) [[ "${2:-}" =~ ^[0-9]$ ]] || die "--camera is 0 (back) or 1 (front)"; cam="$2"; shift 2 ;;
                *) die "Unknown option: $1" ;;
            esac
        done
        [ -n "$every" ] || die "Usage: tx timelapse start <name> --every 10s [--for 2h] [--camera 1]"
        [ "$every" -ge 2 ] || die "--every must be at least 2s (a photo takes about 1-2s)"
        p=$(pid_of "$name") && die "'$name' is already running (pid $p). Stop it: tx timelapse stop $name"
        py=$(command -v python || command -v python3) || need_pkg python
        py=$(command -v python || command -v python3)
        d="$ROOT_DIR/$name"; mkdir -p "$d"
        STATE_DIR="$STATE_DIR" nohup "$py" "$TX_ROOT/scripts/camera/timelapse.py" "$d" "$every" "$dur" "$cam" >> "$d/log" 2>&1 &
        echo $! > "$d/.pid"
        has termux-wake-lock && termux-wake-lock 2>/dev/null
        ok "Timelapse '$name' started: a photo every ${every}s$( [ "$dur" -gt 0 ] && echo " for ${dur}s (~$((dur/every)) frames)")"
        echo "  Frames: $d/frames   Stop: tx timelapse stop $name   Video: tx timelapse make $name" ;;
    stop)
        valid "${1:-}"
        if p=$(pid_of "$1"); then kill "$p"; rm -f "$ROOT_DIR/$1/.pid"; ok "Stopped '$1' ($(frames "$1") frames)"
        else ok "'$1' isn't running ($(frames "$1") frames)"; fi ;;
    list)
        found=0
        printf '%-20s %-9s %-7s %s\n' NAME STATE FRAMES VIDEO
        for d in "$ROOT_DIR"/*/; do
            [ -d "$d" ] || continue; found=1; n=$(basename "$d")
            st=stopped; pid_of "$n" >/dev/null && st=running
            v=-; [ -f "$d$n.mp4" ] && v="$n.mp4"
            printf '%-20s %-9s %-7s %s\n' "$n" "$st" "$(frames "$n")" "$v"
        done
        [ "$found" = 1 ] || echo "  None yet: tx timelapse start <name> --every 10s" ;;
    make)
        name="${1:-}"; valid "$name"; shift
        fps=24
        [ "${1:-}" = --fps ] && { [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--fps needs a number"; fps="$2"; }
        n=$(frames "$name"); [ "$n" -ge 2 ] || die "'$name' has $n frames; need at least 2"
        has ffmpeg || need_pkg ffmpeg
        out="$ROOT_DIR/$name/$name.mp4"
        info "Building $out from $n frames at $fps fps"
        # scale keeps width/height even, which H.264 needs
        ffmpeg -loglevel error -y -framerate "$fps" -i "$ROOT_DIR/$name/frames/%05d.jpg" \
            -vf 'scale=trunc(iw/2)*2:trunc(ih/2)*2' -c:v libx264 -pix_fmt yuv420p "$out" || die "ffmpeg failed"
        ok "$out ($(du -h "$out" | cut -f1), $(( n / fps ))s)"
        echo "  On the Mac: tx timelapse pull $name" ;;
    pull)
        is_termux && die "Run tx timelapse pull on the Mac"
        name="${1:-}"; valid "$name"; dest="${2:-$HOME/Movies}"
        phone_reach
        mkdir -p "$dest"
        scp -q "${PHONE_SSH_OPTS[@]}" "$PHONE_HOST:timelapse/$name/$name.mp4" "$dest/" \
            || die "No video yet? On the phone: tx timelapse make $name"
        ok "Saved $dest/$name.mp4"; open -R "$dest/$name.mp4" 2>/dev/null || true ;;
    -h|--help|help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Unknown: tx timelapse $cmd. See: tx timelapse help" ;;
esac

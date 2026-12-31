#!/usr/bin/env bash
# Shared helpers for termux-config scripts. Source this, don't run it.

[ -n "${_TX_COMMON_LOADED:-}" ] && return 0
_TX_COMMON_LOADED=1

TX_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TX_USER_CONFIG="${TX_USER_CONFIG:-$HOME/.config/termux-config/config}"

# ---------- output ----------
if [ -t 1 ]; then
    C_B=$'\e[1m'; C_G=$'\e[32m'; C_R=$'\e[31m'; C_Y=$'\e[33m'; C_N=$'\e[0m'
else
    C_B=""; C_G=""; C_R=""; C_Y=""; C_N=""
fi
info() { echo "${C_B}==>${C_N} $*"; }
ok()   { echo "  ${C_G}✓${C_N} $*"; }
warn() { echo "  ${C_Y}!${C_N} $*" >&2; }
die()  { echo "${C_R}✗ $*${C_N}" >&2; exit 1; }

# ---------- config: env > user config > defaults ----------
_TX_VARS="SSH_PORT SSH_KEY_TYPE HOST_ALIAS IDENTITY_FILE HTTP_PORT PORT_SEARCH_RANGE
SERVICES EXTRA_PACKAGES BATTERY_WARN_TEMP BACKUP_DIR STATE_DIR
BACKUP_HOST BACKUP_DEST BACKUP_KEEP BACKUP_TIME BACKUP_PATHS BACKUP_EXCLUDE
PHONE_HOST PUSH_EXCLUDE APPS_DIR APP_PORT_START APP_BIND WATCHDOG_INTERVAL HEALTH_FAILS HEALTH_GRACE ADB_TARGET
SENSORS_PORT SENSORS_BIND SENSORS_ALLOW SENSORS_STREAM_URL
MOTION_INTERVAL MOTION_THRESHOLD MOTION_CAMERA MOTION_COOLDOWN MOTION_DIR MOTION_KEEP_DAYS MOTION_WEBHOOK MOTION_MAX_MB
MOTION_VIDEO MOTION_CLIP_BEFORE MOTION_CLIP_AFTER MOTION_CLIP_MAX STATUS_APP STATUS_TITLE STATUS_DAYS STATUS_APPS HEADLESS_DISABLE_APPS"

load_config() {
    local v
    for v in $_TX_VARS; do
        if [ -n "${!v+x}" ]; then eval "_tx_env_$v=\"\${$v}\""; fi
    done
    # shellcheck disable=SC1091
    . "$TX_ROOT/config/defaults.conf"
    # shellcheck disable=SC1090
    [ -f "$TX_USER_CONFIG" ] && . "$TX_USER_CONFIG"
    for v in $_TX_VARS; do
        local saved="_tx_env_$v"
        if [ -n "${!saved+x}" ]; then eval "$v=\"\${$saved}\""; fi
    done
    mkdir -p "$STATE_DIR" "$BACKUP_DIR" 2>/dev/null || true
}
load_config

# ---------- platform ----------
is_termux() { [ -n "${PREFIX:-}" ] && [ -d "/data/data/com.termux" ]; }
require_termux() { is_termux || die "Run this on the phone, inside Termux."; }
require_mac()    { [ "$(uname -s)" = "Darwin" ] || die "Run this on your Mac, not in Termux."; }
has() { command -v "$1" >/dev/null 2>&1; }

# Install Termux packages only if their command is missing.
# Usage: need_pkg <command> [package]   (package defaults to command)
need_pkg() {
    has "$1" && return 0
    require_termux
    info "Installing ${2:-$1}..."
    pkg install -y "${2:-$1}" >/dev/null || die "Failed to install ${2:-$1}"
}

# ---------- locking: one run of each task at a time ----------
# Usage: acquire_lock <name>. Released automatically on exit.
# Stale locks (from a crashed run) are detected by PID and cleared.
acquire_lock() {
    local name="$1" dir="$STATE_DIR/$1.lock"
    if ! mkdir "$dir" 2>/dev/null; then
        local pid; pid=$(cat "$dir/pid" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            die "'$name' is already running (PID $pid). Wait for it, or stop it first."
        fi
        warn "Clearing stale lock for '$name'"
        rm -rf "$dir"; mkdir "$dir" || die "Could not create lock $dir"
    fi
    echo $$ > "$dir/pid"
    # shellcheck disable=SC2064
    trap "rm -rf '$dir'" EXIT INT TERM
}

# ---------- network ----------
port_in_use() {
    local p="$1"
    # A successful connect means something is listening (works on Termux and macOS)
    (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null && return 0
    # Also catch listeners bound to other addresses only
    has ss && ss -tln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$p\$"
}

# Prints the first free port starting at $1 (default HTTP_PORT).
free_port() {
    local start="${1:-$HTTP_PORT}" p
    for ((p = start; p < start + PORT_SEARCH_RANGE; p++)); do
        port_in_use "$p" || { echo "$p"; return 0; }
    done
    die "No free port between $start and $((start + PORT_SEARCH_RANGE - 1))"
}

local_ip() {
    local ip=""
    if has ip; then
        ip=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
        [ -z "$ip" ] && ip=$(ip -4 addr 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | grep -v '^127\.' | head -n1)
    fi
    if [ -z "$ip" ] && has ifconfig; then
        ip=$(ifconfig 2>/dev/null | awk '/inet /{print $2}' | sed 's/addr://' | grep -v '^127\.' | head -n1)
    fi
    echo "$ip"
}

tailscale_ip() {
    has ip && ip -4 addr 2>/dev/null | awk '/inet 100\./{print $2}' | cut -d/ -f1 | head -n1
}

# http://user:pass@host/x -> http://host/x, for showing a URL without its login
hide_login() { echo "$1" | sed -E 's|^([a-z]+://)[^/]*@|\1|'; }

# The port in a URL (80 if it has none)
url_port() {
    local hostport; hostport=$(hide_login "$1" | sed -E 's|^[a-z]+://||; s|[/?].*||')
    case "$hostport" in *:*) echo "${hostport##*:}" ;; *) echo 80 ;; esac
}

# Warns when the camera app's video opens without a login: it listens on the whole
# Wi-Fi, so anyone there could watch without the API token.
warn_open_camera() {
    local code; has curl || return 0
    code=$(curl -s -o /dev/null -m 3 -w '%{http_code}' "$(hide_login "$SENSORS_STREAM_URL")" 2>/dev/null)
    [ "$code" = 200 ] || return 0
    warn "The camera app's video has no login, so anyone on this Wi-Fi can watch it at port $(url_port "$SENSORS_STREAM_URL")."
    echo "    Set a login in IP Webcam, then in $TX_USER_CONFIG:" >&2
    echo "    SENSORS_STREAM_URL=\"http://user:password@127.0.0.1:$(url_port "$SENSORS_STREAM_URL")/video\"" >&2
}

# Prints why <port> must never go on a public tunnel; fails if it's fine to share.
private_port() {
    if [ "$1" = "$SENSORS_PORT" ]; then echo "the camera page and sensors API"
    elif [ "$1" = "$(url_port "$SENSORS_STREAM_URL")" ]; then echo "the camera app's video"
    else return 1; fi
}

# ---------- sshd settings ----------
# The login methods a running sshd offers, e.g. "publickey,password"; empty if it doesn't answer.
ssh_login_methods() {
    ssh -F /dev/null -o PreferredAuthentications=none -o PubkeyAuthentication=no -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -p "$2" "tx-check@$1" true 2>&1 </dev/null \
        | sed -n 's/.*Permission denied (\(.*\)).*/\1/p' | tail -1
}

# Prints sshd_config with key-only login set at the very top. sshd uses the first
# value it finds, so this also wins over included files.
sshd_key_only() {
    echo "# >>> termux-config: key-only login >>>"
    printf '%s\n' "PasswordAuthentication no" "KbdInteractiveAuthentication no" "PubkeyAuthentication yes" "PermitEmptyPasswords no"
    echo "# <<< termux-config: key-only login <<<"
    awk '/^# >>> termux-config: key-only login >>>$/ { skip = 1 } !skip { print }
         /^# <<< termux-config: key-only login <<<$/ { skip = 0 }' "$1"
}

# True if sshd, reading <file> and everything it includes, really refuses passwords.
sshd_refuses_passwords() {
    local eff; eff=$("$(command -v sshd)" -T -f "$1" 2>/dev/null) || return 1
    echo "$eff" | grep -qix 'passwordauthentication no' && echo "$eff" | grep -qix 'kbdinteractiveauthentication no'
}

# ---------- services ----------
SVDIR="${SVDIR:-${PREFIX:-}/var/service}"
export SVDIR

services_available() { has sv && [ -d "$SVDIR" ]; }

# Start sshd exactly once: via runit if it manages sshd, else directly.
ensure_sshd() {
    if services_available && [ -d "$SVDIR/sshd" ] && [ ! -f "$SVDIR/sshd/down" ]; then
        sv up sshd >/dev/null 2>&1 || true
    elif ! pgrep -x sshd >/dev/null; then
        sshd || die "Could not start sshd"
    fi
}

restart_sshd() {
    if services_available && [ -d "$SVDIR/sshd" ] && [ ! -f "$SVDIR/sshd/down" ]; then
        sv restart sshd >/dev/null
    else
        pkill -x sshd 2>/dev/null || true
        sleep 1
        sshd || die "Could not start sshd"
    fi
}

# ---------- files ----------
timestamp() { date +%Y%m%d-%H%M%S; }

# Moves an existing file aside with a timestamp instead of overwriting old backups.
backup_file() {
    local f="$1"
    [ -e "$f" ] || [ -L "$f" ] || return 0
    local dest; dest="$f.bak-$(timestamp)"
    mv "$f" "$dest" && warn "Backed up $f -> $dest"
}

# Lists snapshot folders (named YYYY-MM-DD_HHMMSS) in <dir>, oldest first.
list_snapshots() {
    [ -d "$1" ] || return 0
    find "$1" -mindepth 1 -maxdepth 1 -type d -name '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9]*' \
        -exec basename {} \; | sort
}

# Deletes all but the newest <keep> snapshots in <dir>. Prints what it removed.
prune_snapshots() {
    local dir="$1" keep="$2" total s
    [[ "$keep" =~ ^[0-9]+$ ]] && [ "$keep" -ge 1 ] || die "BACKUP_KEEP must be a number >= 1 (got '$keep')"
    total=$(list_snapshots "$dir" | wc -l | tr -d ' ')
    [ "$total" -le "$keep" ] && return 0
    list_snapshots "$dir" | head -n $((total - keep)) | while read -r s; do
        [ -n "$s" ] && rm -rf "${dir:?}/$s" && echo "$s"
    done
}

# Prints an ssh config with HostName set to <ip> in <alias>'s Host block only.
# The HostName line goes right under "Host ..."; any old HostName in that block is dropped.
# Usage: ssh_config_set_hostname <file> <alias> <ip>  > newfile
ssh_config_set_hostname() {
    awk -v alias="$2" -v ip="$3" '
        tolower($1) == "host" {
            inblock = 0
            for (i = 2; i <= NF; i++) if ($i == alias) inblock = 1
            print
            if (inblock) print "    HostName " ip
            next
        }
        tolower($1) == "match" { inblock = 0 }
        inblock && tolower($1) == "hostname" { next }
        { print }
    ' "$1"
}

# Prints the HostName written in <alias>'s own Host block (not what ssh would pick).
ssh_config_get_hostname() {
    awk -v alias="$2" '
        tolower($1) == "host" { inblock = 0; for (i = 2; i <= NF; i++) if ($i == alias) inblock = 1; next }
        tolower($1) == "match" { inblock = 0 }
        inblock && tolower($1) == "hostname" { print $2; exit }
    ' "$1"
}

# The Tailscale address saved for <alias> by ssh_config_set_away, if any.
ssh_config_get_away() {
    awk -v start="# >>> termux-config: $2 away from home >>>" -v end="# <<< termux-config: $2 away from home <<<" '
        $0 == start { on = 1; next }
        $0 == end { exit }
        on && tolower($1) == "hostname" { print $2; exit }
    ' "$1"
}

# Prints the ssh config with a managed block that sends <alias> to its Tailscale
# address whenever the Wi-Fi address doesn't answer. It goes right before the Host
# block, because ssh uses the first HostName it finds. Without <ts-ip> the block is removed.
# Usage: ssh_config_set_away <file> <alias> <wifi-ip> <port> [ts-ip]  > newfile
ssh_config_set_away() {
    awk -v alias="$2" -v wifi="$3" -v port="$4" -v ts="${5:-}" \
        -v start="# >>> termux-config: $2 away from home >>>" -v end="# <<< termux-config: $2 away from home <<<" '
        $0 == start { skip = 1; next }
        $0 == end && skip { skip = 0; next }
        skip { next }
        tolower($1) == "host" && ts != "" && !done {
            for (i = 2; i <= NF; i++) if ($i == alias) done = 1
            if (done) {
                print start
                print "Match originalhost " alias " exec \"if nc -z -G 1 " wifi " " port " >/dev/null 2>&1; then exit 1; else exit 0; fi\""
                print "    HostName " ts
                print end
            }
        }
        { print }
    ' "$1"
}

# Tailscale gives out 100.64.0.0 - 100.127.255.255 (some mobile networks do too).
is_tailscale_ip() { [[ "$1" =~ ^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; }

default_host_alias() {
    if [ -n "$HOST_ALIAS" ]; then echo "$HOST_ALIAS"; return; fi
    local model; model=$(getprop ro.product.model 2>/dev/null | tr '[:upper:] ' '[:lower:]-' | tr -cd 'a-z0-9-')
    echo "termux-${model:-phone}"
}

# ---------- talking to the phone from the Mac ----------
PHONE_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8)
phone_run() { ssh "${PHONE_SSH_OPTS[@]}" "$PHONE_HOST" "$@"; }

# Checks the phone answers; if its IP changed, finds it again with tx connect.
phone_reach() {
    phone_run true 2>/dev/null && return 0
    warn "Can't reach '$PHONE_HOST'. Looking for the phone on the network..."
    "$TX_ROOT/scripts/ssh/connect.sh" "$PHONE_HOST" >/dev/null 2>&1 || true
    phone_run true 2>/dev/null && { ok "Found it again"; return 0; }
    die "Can't reach the phone ('$PHONE_HOST'). Is Termux open, and is it on the same Wi-Fi or on Tailscale? Try: tx connect"
}

# ---------- app health checks (tx app, watchdog, dash) ----------
# True if the app answers: HTTP 2xx/3xx from <path>, or just an open port when
# path is empty. "off" always passes.
app_probe() {
    local port="$1" path="${2:-}" code
    [ "$path" = off ] && return 0
    [ -n "$port" ] || return 1
    if [ -z "$path" ]; then port_in_use "$port"; return; fi
    if has curl; then
        code=$(curl -s -o /dev/null -m "${HEALTH_TIMEOUT:-5}" -w '%{http_code}' "http://127.0.0.1:$port$path" 2>/dev/null)
    else
        code=$( { exec 3<>"/dev/tcp/127.0.0.1/$port" && printf 'GET %s HTTP/1.0\r\nHost: localhost\r\n\r\n' "$path" >&3 \
                  && head -1 <&3 | cut -d' ' -f2; } 2>/dev/null)
    fi
    [[ "$code" =~ ^[23][0-9][0-9]$ ]]
}

health_file() { echo "$STATE_DIR/health/$1"; }

# Last result the watchdog recorded: "ok", "failing 2/3", "restarted", "off" or "-"
app_health_status() {
    local h; h=$(sed -n 's/^HEALTH=//p' "$APPS_DIR/$1/.tx-app" 2>/dev/null)
    [ "$h" = off ] && { echo off; return; }
    cat "$(health_file "$1")" 2>/dev/null || echo "-"
}

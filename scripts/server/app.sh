#!/usr/bin/env bash
# Run your own apps on the phone as always-on services: each app gets a free
# port, auto-restarts if it crashes, starts on boot, and keeps its own logs.
#
# Usage:
#   tx app deploy <git-url|folder> [name] [--port N] [--cmd "..."] [--health /path|off]
#   tx app list
#   tx app logs <name> [-f]
#   tx app start|stop|restart <name>
#   tx app update <name>          git pull, rebuild, restart
#   tx app rm <name> [--purge]    remove the service (--purge also deletes the code)
#   tx app health <name> [/path|port|off]   show or set the health check
#
# Health checks: the watchdog checks each running app every round. By default it
# checks the port answers; with --health /path it expects an HTTP 2xx/3xx from
# that path. After HEALTH_FAILS failures in a row the app is restarted.
#
# The start command is found automatically, in this order:
#   --cmd, a Procfile "web:" line, package.json (npm start), go.mod (built binary),
#   a folder with index.html (served as a static site, without hidden files),
#   any .py app (Python is installed if missing) with app.py, main.py, server.py or manage.py.
# Apps read their port from $PORT (also passed as --port to Python/Go defaults).

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"

META=".tx-app"                 # per-app settings file inside the app folder
LOG_ROOT="${PREFIX:-}/var/log/sv"

svc_name()   { echo "tx-app-$1"; }
valid_name() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "App name must be lowercase letters, digits or '-'"; }
app_dir()    { echo "$APPS_DIR/$1"; }
need_svc()   { services_available || die "Service manager missing. Run 'tx server setup' first."; }

# Name from a git URL or folder: https://x/y/my-app.git -> my-app
name_from_src() {
    local n="${1%/}"; n="${n##*/}"; n="${n%.git}"
    echo "$n" | tr '[:upper:]_. ' '[:lower:]---' | tr -cd 'a-z0-9-'
}

is_git_url() { [[ "$1" =~ ^(https?://|git@|ssh://) ]]; }

# Prints the start command for the app in folder $1, or nothing if unknown.
detect_cmd() {
    local d="$1" f
    if [ -f "$d/Procfile" ]; then
        f=$(sed -n 's/^web:[[:space:]]*//p' "$d/Procfile" | head -1)
        [ -n "$f" ] && { echo "$f"; return; }
    fi
    if [ -f "$d/package.json" ]; then
        if grep -q '"start"[[:space:]]*:' "$d/package.json"; then echo "npm start"; return; fi
        for f in server.js index.js app.js main.js; do
            [ -f "$d/$f" ] && { echo "node $f"; return; }
        done
    fi
    if [ -f "$d/go.mod" ]; then echo "./app"; return; fi
    if [ -f "$d/requirements.txt" ] || [ -f "$d/pyproject.toml" ] || ls "$d"/*.py >/dev/null 2>&1; then
        [ -f "$d/manage.py" ] && { echo 'python manage.py runserver $HOST:$PORT'; return; }
        for f in app.py main.py server.py; do
            [ -f "$d/$f" ] && { echo "python $f"; return; }
        done
    fi
    if [ -f "$d/index.html" ]; then printf 'python %q\n' "$TX_ROOT/scripts/server/static.py"; return; fi
}

# Installs dependencies / builds. Python deps go into a venv inside the app.
build_app() {
    local d="$1"
    if [ -f "$d/package.json" ]; then
        need_pkg node nodejs
        info "Installing npm packages"
        local npm_cmd=install
        [ -f "$d/package-lock.json" ] && npm_cmd=ci
        if grep -q '"build"[[:space:]]*:' "$d/package.json"; then
            # Build tools are usually dev dependencies, so install everything first
            (cd "$d" && npm "$npm_cmd" --no-audit --no-fund && npm run build) || die "npm build failed"
        else
            (cd "$d" && npm "$npm_cmd" --omit=dev --no-audit --no-fund) || die "npm install failed"
        fi
    fi
    if [ -f "$d/go.mod" ]; then
        need_pkg go golang
        info "Building Go binary"
        (cd "$d" && go build -o app .) || die "go build failed"
    fi
    if ls "$d"/*.py >/dev/null 2>&1; then need_pkg python; fi
    if [ -f "$d/requirements.txt" ] || [ -f "$d/pyproject.toml" ]; then
        need_pkg python
        info "Installing Python packages (in $d/.venv)"
        [ -d "$d/.venv" ] || python -m venv "$d/.venv" || die "Could not create venv"
        if [ -f "$d/requirements.txt" ]; then "$d/.venv/bin/pip" install -q -r "$d/requirements.txt" || die "pip install failed"
        else "$d/.venv/bin/pip" install -q "$d" || die "pip install failed"; fi
    fi
    return 0
}

# Makes sure the program the start command runs exists: installs it if it's a
# known Termux package, otherwise stops with a clear message before any service is made.
ensure_cmd() {
    local d="$1" prog="${2%% *}"
    case "$prog" in ./*|*=*|"") return 0 ;; esac   # built binary, or env assignment
    has "$prog" || [ -x "$d/.venv/bin/$prog" ] || [ -x "$d/node_modules/.bin/$prog" ] && return 0
    case "$prog" in
        python|python3|pip|pip3) need_pkg "$prog" python ;;
        node|npm|npx)            need_pkg "$prog" nodejs ;;
        go)                      need_pkg go golang ;;
        php|ruby|perl)           need_pkg "$prog" ;;
        java)                    need_pkg java openjdk-17 ;;
        *) die "'$prog' isn't installed. Install it (pkg install <package>) or fix the start command with --cmd." ;;
    esac
}

meta_get() { sed -n "s/^$2=//p" "$(app_dir "$1")/$META" 2>/dev/null | head -1; }

# The address an app listens on: its own setting (tx app share/private), else APP_BIND.
bind_of() {
    case "$(meta_get "$1" BIND)" in wifi) echo 0.0.0.0 ;; private) echo 127.0.0.1 ;; *) echo "$APP_BIND" ;; esac
}

# Writes the runit service. The command runs via sh so pipes and $PORT work.
write_service() {
    local name="$1" dir="$2" port="$3" cmd="$4" svc; svc=$(svc_name "$name")
    local sd="$SVDIR/$svc" ld="$LOG_ROOT/$svc"
    mkdir -p "$sd/log" "$ld"
    # Servers that ignore $HOST but have an option for it
    # shellcheck disable=SC2016
    cmd="${cmd//runserver 0.0.0.0:/runserver \$HOST:}"
    if [[ "$cmd" == *"-m http.server"* && "$cmd" != *--bind* && "$cmd" != *" -b "* ]]; then
        # shellcheck disable=SC2016
        cmd="${cmd/-m http.server/-m http.server --bind \$HOST}"
    fi
    {
        echo '#!/data/data/com.termux/files/usr/bin/sh'
        echo '# Managed by termux-config (tx app)'
        echo 'exec 2>&1'
        printf 'cd %q || exit 1\n' "$dir"
        echo "export PORT=$port HOST=$(bind_of "$name") NODE_ENV=production"
        # shellcheck disable=SC2016
        echo '[ -f .env ] && set -a && . ./.env && set +a'
        # shellcheck disable=SC2016
        echo '[ -d .venv ] && PATH="$PWD/.venv/bin:$PATH"'
        printf 'exec sh -c %q\n' "$cmd"
    } > "$sd/run"
    printf '#!/data/data/com.termux/files/usr/bin/sh\nexec svlogd -tt %q\n' "$ld" > "$sd/log/run"
    chmod +x "$sd/run" "$sd/log/run"
}

svc_state() { sv status "$(svc_name "$1")" 2>/dev/null | cut -d: -f1; }

wait_running() {
    local svc; svc=$(svc_name "$1")
    # runsvdir picks up a new service within ~5s (skipped when TX_APP_SETTLE=0, in tests)
    [ "${TX_APP_SETTLE:-2}" = 0 ] || for _ in 1 2 3 4 5 6; do [ -e "$SVDIR/$svc/supervise" ] && break; sleep 1; done
    sv-enable "$svc" >/dev/null 2>&1 || sv up "$svc" >/dev/null 2>&1
    sleep "${TX_APP_SETTLE:-2}"
    [ "$(svc_state "$1")" = "run" ]
}

print_urls() {
    local name="$1" port="$2" ip ts
    echo "  Local:     http://localhost:$port"
    if [ "$(bind_of "$name")" = 127.0.0.1 ]; then
        echo "  Private:   from the Mac: tx open $name   (open it to your Wi-Fi: tx app share $name)"
        echo "  Public:    tx tunnel quick $port"
        return
    fi
    ip=$(local_ip);     [ -n "$ip" ] && echo "  Wi-Fi:     http://$ip:$port"
    ts=$(tailscale_ip); [ -n "$ts" ] && echo "  Tailscale: http://$ts:$port"
    echo "  Public:    tx tunnel quick $port"
}

cmd_deploy() {
    local src="" name="" port="" cmd="" health="-"
    while [ $# -gt 0 ]; do
        case "$1" in
            --port) port="${2:-}"; shift 2 ;;
            --cmd)  cmd="${2:-}"; shift 2 ;;
            --health) health="${2:-}"; shift 2 ;;
            -*)     die "Unknown option: $1" ;;
            *)      if [ -z "$src" ]; then src="$1"; elif [ -z "$name" ]; then name="$1"; fi; shift ;;
        esac
    done
    [ -n "$src" ] || die "Usage: tx app deploy <git-url|folder> [name] [--port N] [--cmd \"...\"]"
    [ -n "$name" ] || name=$(name_from_src "$src")
    valid_name "$name"
    need_svc
    acquire_lock "app-$name"

    local dir; dir=$(app_dir "$name")
    mkdir -p "$APPS_DIR"
    if is_git_url "$src"; then
        need_pkg git
        if [ -d "$dir/.git" ]; then info "Updating $name"; git -C "$dir" pull --ff-only -q || die "git pull failed"
        else info "Cloning $src"; git clone -q --depth 1 "$src" "$dir" || die "git clone failed"; fi
    else
        [ -d "$src" ] || die "Not a git URL or folder: $src"
        src="$(cd "$src" && pwd)"
        if [ "$src" != "$dir" ]; then
            [ -e "$dir" ] && [ ! -f "$dir/$META" ] && die "$dir exists and isn't a tx app. Pick another name."
            info "Copying $src"
            mkdir -p "$dir" && cp -R "$src/." "$dir/" || die "Copy failed"
        fi
    fi

    # Keep the port from an earlier deploy so URLs don't change
    [ -n "$port" ] || port=$(meta_get "$name" PORT)
    if [ -n "$port" ]; then
        [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1024 ] || die "Port must be a number >= 1024"
        if port_in_use "$port" && [ "$(svc_state "$name")" != "run" ]; then die "Port $port is busy. Omit --port to pick a free one."; fi
    else
        # Skip ports of apps that are stopped or still starting, too
        port="$APP_PORT_START"
        while port=$(free_port "$port") && grep -qsx "PORT=$port" "$APPS_DIR"/*/"$META"; do port=$((port + 1)); done
        [ -n "$port" ] || exit 1
    fi

    [ -n "$cmd" ] || cmd=$(meta_get "$name" CMD)
    [ -n "$cmd" ] || cmd=$(detect_cmd "$dir")
    [ -n "$cmd" ] || die "Couldn't tell how to start this app. Pass --cmd \"your start command\" (it gets \$PORT)."

    # http.server hands out every file in the app folder, including .env
    if [[ "$cmd" == *http.server* && "$cmd" != *--directory* && "$cmd" != *"-d "* ]]; then
        warn "python -m http.server also serves hidden files like .env. For a static site, use:"
        echo "    --cmd 'python $TX_ROOT/scripts/server/static.py'" >&2
    fi

    if [ -z "${TX_APP_SKIP_BUILD:-}" ]; then
        build_app "$dir"
        ensure_cmd "$dir" "$cmd"
    fi

    # "-" = not given: keep the earlier setting (default: check the port answers)
    [ "$health" = "-" ] && health=$(meta_get "$name" HEALTH)
    valid_health "$health"
    local bind; bind=$(meta_get "$name" BIND)
    printf 'SRC=%s\nPORT=%s\nCMD=%s\nHEALTH=%s\nBIND=%s\n' "$src" "$port" "$cmd" "$health" "$bind" > "$dir/$META"
    write_service "$name" "$dir" "$port" "$cmd"
    sv restart "$(svc_name "$name")" >/dev/null 2>&1 || true

    if wait_running "$name"; then ok "$name running on port $port"
    else warn "$name isn't running yet. Check: tx app logs $name"; fi
    echo "  Command:   $cmd"
    print_urls "$name" "$port"
}

valid_health() {
    case "$1" in ""|off|/*) return 0 ;; esac
    die "Health check must be a URL path like /health, or 'off' (default: check the port answers)"
}

cmd_list() {
    local found=0 d name
    printf '%-20s %-6s %-8s %-14s %s\n' NAME PORT STATE HEALTH COMMAND
    for d in "$APPS_DIR"/*/; do
        [ -f "$d$META" ] || continue
        found=1; name=$(basename "$d")
        printf '%-20s %-6s %-8s %-14s %s\n' "$name" "$(meta_get "$name" PORT)" "$(svc_state "$name" || true)" \
            "$(app_health_status "$name")" "$(meta_get "$name" CMD)"
    done
    [ "$found" = 1 ] || echo "  No apps yet. Deploy one: tx app deploy <git-url|folder>"
}

# Rewrites an app's service with its current address; restarts it only if it's running.
rebind_app() {
    local name="$1"
    [ -d "$SVDIR/$(svc_name "$name")" ] || return 0
    write_service "$name" "$(app_dir "$name")" "$(meta_get "$name" PORT)" "$(meta_get "$name" CMD)"
    [ "$(svc_state "$name")" = run ] || return 0
    sv restart "$(svc_name "$name")" >/dev/null || { warn "$name didn't restart. Check: tx app logs $name"; return 1; }
}

existing() {
    local name="${1:-}"
    [ -n "$name" ] || die "Which app? See: tx app list"
    valid_name "$name"
    [ -f "$(app_dir "$name")/$META" ] || die "No app named '$name'. See: tx app list"
}

cmd="${1:-list}"; [ $# -gt 0 ] && shift
case "$cmd" in
    deploy) cmd_deploy "$@" ;;
    list|ls) cmd_list ;;
    health)
        existing "${1:-}"
        if [ -z "${2:-}" ]; then
            h=$(meta_get "$1" HEALTH)
            echo "Check:  ${h:-port answers}"; echo "Status: $(app_health_status "$1")"
            if app_probe "$(meta_get "$1" PORT)" "$h"; then ok "Responding now"; else warn "Not responding now"; fi
        else
            [ "$2" = port ] && set -- "$1" ""
            valid_health "$2"
            f="$(app_dir "$1")/$META"
            grep -v '^HEALTH=' "$f" > "$f.tmp"; echo "HEALTH=$2" >> "$f.tmp"; mv "$f.tmp" "$f"
            ok "$1 health check: ${2:-port answers}"
        fi ;;
    port) existing "${1:-}"; meta_get "$1" PORT ;;
    url)  existing "${1:-}"; print_urls "$1" "$(meta_get "$1" PORT)" ;;
    share|private)
        existing "${1:-}"; need_svc
        f="$(app_dir "$1")/$META"; b=private; [ "$cmd" = share ] && b=wifi
        grep -v '^BIND=' "$f" > "$f.tmp"; echo "BIND=$b" >> "$f.tmp"; mv "$f.tmp" "$f"
        rebind_app "$1" || exit 1
        if [ "$b" = wifi ]; then ok "$1 is open to your Wi-Fi and Tailscale"; else ok "$1 is private to the phone"; fi
        print_urls "$1" "$(meta_get "$1" PORT)" ;;
    rebind)     # after APP_BIND changes (tx lockdown)
        rc=0
        for d in "$APPS_DIR"/*/; do
            [ -f "$d$META" ] || continue
            n=$(basename "$d")
            if rebind_app "$n"; then ok "$n: $([ "$(bind_of "$n")" = 127.0.0.1 ] && echo private || echo "open to the Wi-Fi")"; else rc=1; fi
        done
        exit $rc ;;
    dir) n="${1:-}"; [ -n "$n" ] || die "Usage: tx app dir <name>"; valid_name "$n"; app_dir "$n" ;;
    logs)
        existing "${1:-}"; f="$LOG_ROOT/$(svc_name "$1")/current"
        [ -f "$f" ] || die "No logs yet: $f"
        if [ "${2:-}" = "-f" ]; then exec tail -f "$f"; else tail -n 50 "$f"; fi ;;
    start|stop|restart)
        existing "${1:-}"; need_svc
        case "$cmd" in start) a=up ;; stop) a=down ;; *) a=restart ;; esac
        sv "$a" "$(svc_name "$1")" >/dev/null || die "sv $a failed"
        ok "$1: $cmd" ;;
    update)
        existing "${1:-}"
        src=$(meta_get "$1" SRC)
        cmd_deploy "$src" "$1" ;;
    rm|remove)
        existing "${1:-}"; need_svc
        svc=$(svc_name "$1")
        sv-disable "$svc" >/dev/null 2>&1 || sv down "$svc" >/dev/null 2>&1 || true
        rm -rf "${SVDIR:?}/$svc"
        if [ "${2:-}" = "--purge" ]; then rm -rf "$(app_dir "$1")"; ok "Removed $1 and its code"
        else rm -f "$(app_dir "$1")/$META"; ok "Removed service $1 (code kept in $(app_dir "$1"))"; fi ;;
    -h|--help|help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' ;;
    *) die "Unknown: tx app $cmd. See: tx app help" ;;
esac

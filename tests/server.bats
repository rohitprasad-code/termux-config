#!/usr/bin/env bats
# Tests for `tx app` and `tx watchdog` with a fake runit: `sv` keeps each
# service's state in a file, so no real services are started.

load helpers

setup() {
    isolate
    export SVDIR="$BATS_TEST_TMPDIR/sv" APPS_DIR="$BATS_TEST_TMPDIR/apps"
    export PREFIX="$BATS_TEST_TMPDIR/prefix" TX_APP_SKIP_BUILD=1 TX_APP_SETTLE=0
    export APP_PORT_START=18100
    mkdir -p "$SVDIR" "$BATS_TEST_TMPDIR/bin"
    B="$BATS_TEST_TMPDIR/bin"
    cat > "$B/sv" <<'EOF'
#!/usr/bin/env bash
a="$1"; s="$2"; echo "sv $a $s" >> "$SVDIR/../sv-calls"
case "$a" in
  status) [ -d "$SVDIR/$s" ] || exit 1
          if [ -f "$SVDIR/$s/.up" ]; then echo "run: $s: (pid 1) 5s"; else echo "down: $s: 5s"; fi ;;
  up|restart) [ -d "$SVDIR/$s" ] && touch "$SVDIR/$s/.up" ;;
  down) rm -f "$SVDIR/$s/.up" ;;
esac
EOF
    printf '#!/bin/sh\nmkdir -p "$SVDIR/$1/supervise"; rm -f "$SVDIR/$1/down"; touch "$SVDIR/$1/.up"\n' > "$B/sv-enable"
    printf '#!/bin/sh\ntouch "$SVDIR/$1/down"; rm -f "$SVDIR/$1/.up"\n' > "$B/sv-disable"
    # runsvdir "running", sshd not running
    printf '#!/bin/sh\ncase "$*" in *runsvdir*) exit 0 ;; esac\nexit 1\n' > "$B/pgrep"
    chmod +x "$B/"*
    export PATH="$B:$PATH"
    SRC="$BATS_TEST_TMPDIR/src"; mkdir -p "$SRC"
}

meta() { sed -n "s/^$2=//p" "$APPS_DIR/$1/.tx-app"; }

@test "app deploy: folder with --cmd becomes a running service on a free port" {
    echo "hi" > "$SRC/index.html"
    run "$ROOT/tx" app deploy "$SRC" web --cmd 'python -m http.server $PORT'
    [ "$status" -eq 0 ]
    [[ "$output" == *"web running on port"* ]] || false
    port=$(meta web PORT)
    [ "$port" -ge 18100 ]
    grep -q "export PORT=$port" "$SVDIR/tx-app-web/run"
    grep -q 'http.server' "$SVDIR/tx-app-web/run"
    [ -f "$APPS_DIR/web/index.html" ]
    run "$ROOT/tx" app list
    [[ "$output" == *"web"*"$port"*"run"* ]] || false
}

@test "app deploy: redeploy keeps the same port and command" {
    "$ROOT/tx" app deploy "$SRC" web --cmd 'sleep 100' >/dev/null
    p1=$(meta web PORT)
    "$ROOT/tx" app deploy "$SRC" web >/dev/null
    [ "$(meta web PORT)" = "$p1" ]
    [ "$(meta web CMD)" = "sleep 100" ]
}

@test "app deploy: never reuses the port of an app that isn't listening" {
    for n in one two three; do "$ROOT/tx" app deploy "$SRC" $n --cmd 'sleep 100' >/dev/null; done
    [ "$(for n in one two three; do meta $n PORT; done | sort -u | wc -l)" -eq 3 ]
}

@test "app deploy: detects the start command" {
    printf 'web: gunicorn app:app\n' > "$SRC/Procfile"; echo x > "$SRC/app.py"
    "$ROOT/tx" app deploy "$SRC" proc >/dev/null
    [ "$(meta proc CMD)" = "gunicorn app:app" ]

    s2="$BATS_TEST_TMPDIR/node"; mkdir -p "$s2"
    echo '{ "scripts": { "start": "node server.js" } }' > "$s2/package.json"
    "$ROOT/tx" app deploy "$s2" >/dev/null
    [ "$(meta node CMD)" = "npm start" ]

    s3="$BATS_TEST_TMPDIR/My_Py"; mkdir -p "$s3"; echo x > "$s3/main.py"
    "$ROOT/tx" app deploy "$s3" >/dev/null
    [ "$(meta my-py CMD)" = "python main.py" ]

    s4="$BATS_TEST_TMPDIR/site"; mkdir -p "$s4"; echo x > "$s4/index.html"
    run "$ROOT/tx" app deploy "$s4"
    [ "$(meta site CMD)" = "python $ROOT/scripts/server/static.py" ]
    [[ "$output" != *"hidden files"* ]] || false
    run "$ROOT/tx" app deploy "$s4" old --cmd 'python -m http.server $PORT'
    [[ "$output" == *"hidden files"* ]] || false
}

@test "app deploy: unknown app type asks for --cmd" {
    echo hi > "$SRC/readme.txt"
    run "$ROOT/tx" app deploy "$SRC" mystery
    [ "$status" -ne 0 ]
    [[ "$output" == *"--cmd"* ]] || false
    [ ! -d "$SVDIR/tx-app-mystery" ]
}

@test "app deploy: a start command that isn't installed stops before making a service" {
    echo hi > "$SRC/readme.txt"
    unset TX_APP_SKIP_BUILD
    run "$ROOT/tx" app deploy "$SRC" ghost --cmd 'no-such-prog-xyz --serve'
    [ "$status" -ne 0 ]
    [[ "$output" == *"'no-such-prog-xyz' isn't installed"* ]] || false
    [ ! -d "$SVDIR/tx-app-ghost" ]
    # an installed program passes the check
    run "$ROOT/tx" app deploy "$SRC" ok --cmd 'sleep 100'
    [ "$status" -eq 0 ]
}

@test "app deploy: rejects bad names and low ports" {
    run "$ROOT/tx" app deploy "$SRC" Bad_Name --cmd x
    [ "$status" -ne 0 ]
    run "$ROOT/tx" app deploy "$SRC" ok --cmd x --port 80
    [ "$status" -ne 0 ]
    [[ "$output" == *">= 1024"* ]] || false
}

@test "app stop/start/rm: rm keeps code, --purge deletes it" {
    "$ROOT/tx" app deploy "$SRC" web --cmd 'sleep 1' >/dev/null
    "$ROOT/tx" app stop web
    [ ! -f "$SVDIR/tx-app-web/.up" ]
    "$ROOT/tx" app start web
    [ -f "$SVDIR/tx-app-web/.up" ]
    "$ROOT/tx" app rm web
    [ ! -d "$SVDIR/tx-app-web" ]
    [ -d "$APPS_DIR/web" ]
    run "$ROOT/tx" app logs web
    [ "$status" -ne 0 ]

    "$ROOT/tx" app deploy "$SRC" web2 --cmd 'sleep 1' >/dev/null
    "$ROOT/tx" app rm web2 --purge
    [ ! -d "$APPS_DIR/web2" ]
}

@test "watchdog check: restarts stopped services, leaves disabled ones alone" {
    mkdir -p "$SVDIR/crashed" "$SVDIR/healthy" "$SVDIR/disabled"
    touch "$SVDIR/healthy/.up" "$SVDIR/disabled/down"
    export WATCHDOG_LOG="$BATS_TEST_TMPDIR/wd.log"
    run "$ROOT/tx" watchdog check
    [ "$status" -eq 0 ]
    [[ "$output" == *"crashed was down; starting it"* ]] || false
    [ -f "$SVDIR/crashed/.up" ]
    [ ! -f "$SVDIR/disabled/.up" ]
    [[ "$output" != *healthy* ]] || false
    grep -q crashed "$WATCHDOG_LOG"

    run "$ROOT/tx" watchdog check
    [[ "$output" != *"starting it"* ]] || false   # nothing left to fix (other warnings depend on the machine)
}

@test "dash --local: shows services, apps with URLs, and watchdog state" {
    mkdir -p "$SVDIR/sshd" "$SVDIR/crond"; touch "$SVDIR/sshd/.up" "$SVDIR/crond/down"
    "$ROOT/tx" app deploy "$SRC" web --cmd 'sleep 1' >/dev/null
    run "$ROOT/tx" dash --local --once
    [ "$status" -eq 0 ]
    [[ "$output" == *"sshd"*"up"* ]] || false
    [[ "$output" == *"crond"*"disabled"* ]] || false
    [[ "$output" == *"web"*"http://"*":181"* ]] || false
    [[ "$output" != *"tx-app-web"* ]] || false
    [[ "$output" == *"Watchdog"*"off"* ]] || false
    run "$ROOT/tx" dash --local --once abc
    [ "$status" -ne 0 ]
}

# --- app health checks ---
start_http() {   # serve $1 on $2 in the background
    (cd "$1" && exec python3 -m http.server "$2" --bind 127.0.0.1 >/dev/null 2>&1) 3>&- &
    HTTP_PID=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do with_lib "port_in_use $2" && return 0; sleep 0.3; done
    return 1
}
teardown() { [ -n "${HTTP_PID:-}" ] && { kill "$HTTP_PID"; wait "$HTTP_PID"; } 2>/dev/null; true; }
hstat() { cat "$STATE_DIR/health/$1" 2>/dev/null; }

@test "health: a silent port fails 3 times, then the app is restarted; recovers to ok" {
    command -v python3 >/dev/null || skip "python3 needed"
    export HEALTH_GRACE=0 WATCHDOG_LOG="$BATS_TEST_TMPDIR/wd.log"
    port=$(with_lib "free_port 18500")
    "$ROOT/tx" app deploy "$SRC" web --cmd 'sleep 1' --port "$port" >/dev/null
    "$ROOT/tx" watchdog check >/dev/null; [ "$(hstat web)" = "failing 1/3" ]
    "$ROOT/tx" watchdog check >/dev/null; [ "$(hstat web)" = "failing 2/3" ]
    : > "$BATS_TEST_TMPDIR/sv-calls"
    run "$ROOT/tx" watchdog check
    [[ "$output" == *"web failed its health check port $port 3 times; restarting"* ]] || false
    grep -q "restart tx-app-web" "$BATS_TEST_TMPDIR/sv-calls"
    [ "$(hstat web)" = restarted ]

    start_http "$SRC" "$port"
    "$ROOT/tx" watchdog check >/dev/null
    [ "$(hstat web)" = ok ]
    run "$ROOT/tx" app list
    [[ "$output" == *"web"*"ok"* ]] || false
}

@test "health: HTTP path must return 2xx/3xx" {
    command -v python3 >/dev/null || skip "python3 needed"
    export HEALTH_GRACE=0
    port=$(with_lib "free_port 18600")
    echo ok > "$SRC/health"
    "$ROOT/tx" app deploy "$SRC" api --cmd 'sleep 1' --port "$port" --health /health >/dev/null
    start_http "$APPS_DIR/api" "$port"
    "$ROOT/tx" watchdog check >/dev/null
    [ "$(hstat api)" = ok ]
    "$ROOT/tx" app health api /missing
    "$ROOT/tx" watchdog check >/dev/null
    [ "$(hstat api)" = "failing 1/3" ]
    run "$ROOT/tx" app health api
    [[ "$output" == *"/missing"* ]] || false
    [[ "$output" == *"Not responding"* ]] || false
}

@test "health: skipped during the start-up grace period and when off" {
    port=$(with_lib "free_port 18700")
    "$ROOT/tx" app deploy "$SRC" web --cmd 'sleep 1' --port "$port" >/dev/null
    HEALTH_GRACE=60 "$ROOT/tx" watchdog check >/dev/null
    [ -z "$(hstat web)" ]
    "$ROOT/tx" app health web off
    HEALTH_GRACE=0 "$ROOT/tx" watchdog check >/dev/null
    [ -z "$(hstat web)" ]
    run "$ROOT/tx" app list
    [[ "$output" == *"web"*"off"* ]] || false
    # redeploy keeps the setting
    "$ROOT/tx" app deploy "$SRC" web >/dev/null
    grep -q '^HEALTH=off$' "$APPS_DIR/web/.tx-app"
    run "$ROOT/tx" app deploy "$SRC" web --health nope
    [ "$status" -ne 0 ]
}

# --- uptime history and status page ---
@test "watchdog records uptime: running unchecked app up, stopped app down, disabled skipped" {
    export HEALTH_GRACE=0 UPTIME_DIR="$BATS_TEST_TMPDIR/uptime"
    "$ROOT/tx" app deploy "$SRC" a --cmd 'sleep 1' --health off >/dev/null
    "$ROOT/tx" app deploy "$SRC" b --cmd 'sleep 1' --health off >/dev/null
    "$ROOT/tx" app deploy "$SRC" c --cmd 'sleep 1' --health off >/dev/null
    rm -f "$SVDIR/tx-app-b/.up"                                # crashed
    touch "$SVDIR/tx-app-c/down"; rm -f "$SVDIR/tx-app-c/.up"  # stopped on purpose
    # keep the watchdog from reviving b first: make sv up a no-op for this run
    printf '#!/bin/sh\n[ "$1" = up ] && exit 0\nexec %s "$@"\n' "$BATS_TEST_TMPDIR/bin/sv.real" > "$BATS_TEST_TMPDIR/bin/sv.wrap"
    mv "$BATS_TEST_TMPDIR/bin/sv" "$BATS_TEST_TMPDIR/bin/sv.real"; mv "$BATS_TEST_TMPDIR/bin/sv.wrap" "$BATS_TEST_TMPDIR/bin/sv"
    chmod +x "$BATS_TEST_TMPDIR/bin/sv"
    "$ROOT/tx" watchdog check >/dev/null
    grep -q ' up$' "$UPTIME_DIR/a.log"
    grep -q ' down$' "$UPTIME_DIR/b.log"
    [ ! -f "$UPTIME_DIR/c.log" ]
}

@test "status page: builds from history, shows outage, leaks no ports" {
    command -v python3 >/dev/null || skip "python3 needed"
    export UPTIME_DIR="$BATS_TEST_TMPDIR/uptime" STATUS_NOW=1765000000 STATUS_TITLE="Rohit's apps"
    mkdir -p "$UPTIME_DIR"
    for i in 1 2 3 4; do echo "$((STATUS_NOW - i*60)) up" >> "$UPTIME_DIR/api.log"; done
    printf '%s up\n%s down\n' $((STATUS_NOW-120)) $((STATUS_NOW-60)) > "$UPTIME_DIR/blog.log"
    "$ROOT/tx" app deploy "$SRC" api --cmd 'sleep 1' --port 18901 >/dev/null
    "$ROOT/tx" app deploy "$SRC" blog --cmd 'sleep 1' --port 18902 >/dev/null
    run "$ROOT/tx" status-page enable
    [ "$status" -eq 0 ]
    page="$APPS_DIR/status/public/index.html"
    grep -q "Partial outage" "$page"
    grep -q "Rohit&#x27;s apps" "$page"
    grep -q ">api<" "$page"; grep -q ">blog<" "$page"
    ! grep -q "1890[12]" "$page"
    ! grep -q ">status<" "$page"                 # doesn't list itself
    [ ! -e "$APPS_DIR/status/public/.tx-app" ]  # settings file isn't served
    grep -q 'directory.*public' "$SVDIR/tx-app-status/run"
    python3 -c "import json;d=json.load(open('$APPS_DIR/status/public/status.json'));a={x['name']:x for x in d['apps']};assert a['api']['uptime']==100 and a['blog']['state']=='down' and a['blog']['uptime']==50"
    "$ROOT/tx" status-page disable
    [ ! -d "$APPS_DIR/status" ]
}

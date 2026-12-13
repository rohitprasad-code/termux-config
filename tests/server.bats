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
    [[ "$output" == *"All good"* ]] || false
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

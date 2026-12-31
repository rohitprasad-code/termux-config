#!/usr/bin/env bats
# Tests for `tx lockdown`, per-app sharing and `tx open`, with a fake runit and ssh.
# Apps are really started from their service files to see who can reach them.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    export SVDIR="$BATS_TEST_TMPDIR/sv" APPS_DIR="$BATS_TEST_TMPDIR/apps" PREFIX="$BATS_TEST_TMPDIR/prefix"
    export TX_APP_SKIP_BUILD=1 TX_APP_SETTLE=0 TX_LOCKDOWN_LOCAL=1 SENSORS_PORT=18765
    APP_PORT_START=$((20000 + RANDOM % 9000)); export APP_PORT_START
    export METHODS="$BATS_TEST_TMPDIR/methods"; echo publickey > "$METHODS"
    unset APP_BIND SENSORS_BIND
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B" "$SVDIR" "$BATS_TEST_TMPDIR/src"
    cat > "$B/sv" <<'SV'
#!/usr/bin/env bash
echo "$1 $2" >> "$SVDIR/../sv-calls"
case "$1" in
  status) if [ -f "$SVDIR/$2/.up" ]; then echo "run: $2: (pid 1) 5s"; else echo "down: $2: 5s"; fi ;;
  up|restart) touch "$SVDIR/$2/.up" ;;
  down) rm -f "$SVDIR/$2/.up" ;;
esac
SV
    printf '#!/bin/sh\nmkdir -p "$SVDIR/$1/supervise"; touch "$SVDIR/$1/.up"\n' > "$B/sv-enable"
    printf '#!/bin/sh\nexit 1\n' > "$B/pgrep"
    printf '#!/bin/sh\necho "$*" >> "$METHODS.calls"\n[ -s "$METHODS" ] && echo "x: Permission denied ($(cat "$METHODS"))." >&2\nexit 255\n' > "$B/ssh"
    printf '#!/bin/sh\nexec python3 "$@"\n' > "$B/python"
    chmod +x "$B/"*; export PATH="$B:$PATH"
    PIDS=""
}
teardown() { local p; for p in $PIDS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done; true; }

deploy() { "$ROOT/tx" app deploy "$BATS_TEST_TMPDIR/src" "$1" --cmd "$2" >/dev/null; }
port_of() { "$ROOT/tx" app port "$1"; }
start() {   # really runs an app's service file
    sh "$SVDIR/tx-app-$1/run" >/dev/null 2>&1 3>&- &
    PIDS="$PIDS $!"; local p; p=$(port_of "$1")
    for _ in $(seq 1 50); do with_lib "port_in_use $p" && return 0; sleep 0.1; done; return 1
}
runs() { grep -c 'HOST=127.0.0.1' "$SVDIR/tx-app-$1/run"; }

@test "lockdown: settings, apps and sensors go private; running it twice changes nothing; undo restores" {
    mkdir -p "$(dirname "$TX_USER_CONFIG")"; printf 'SENSORS_BIND=0.0.0.0\nHTTP_PORT=9999' > "$TX_USER_CONFIG"   # no final newline
    cp "$TX_USER_CONFIG" "$BATS_TEST_TMPDIR/before"
    deploy one 'sleep 9'; deploy two 'sleep 9'; "$ROOT/tx" app stop two
    mkdir -p "$SVDIR/tx-sensors"
    export TX_LOCKDOWN_IP=127.0.0.1 TX_LOCKDOWN_PORTS="1 2"
    run "$ROOT/tx" lockdown
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Locked down"* ]] || false
    [ "$(runs one)" = 1 ]; [ "$(runs two)" = 1 ]
    [ ! -f "$SVDIR/tx-app-two/.up" ]                      # stopped stays stopped
    [ ! -f "$SVDIR/tx-sensors/.up" ]
    grep -q 'SENSORS_BIND=127.0.0.1' "$SVDIR/tx-sensors/run"
    "$ROOT/tx" config | grep -qE 'HTTP_PORT +9999'
    cp "$TX_USER_CONFIG" "$BATS_TEST_TMPDIR/once"
    "$ROOT/tx" lockdown >/dev/null
    cmp "$TX_USER_CONFIG" "$BATS_TEST_TMPDIR/once"
    deploy three 'sleep 9'; [ "$(runs three)" = 1 ]       # new apps are private too
    "$ROOT/tx" lockdown --undo
    [ "$(cat "$TX_USER_CONFIG")" = "$(cat "$BATS_TEST_TMPDIR/before")" ]
    [ "$(runs one)" = 0 ]
    grep -q 'SENSORS_BIND=0.0.0.0' "$SVDIR/tx-sensors/run"
}

@test "lockdown: other devices really can't reach private apps, and shared ones are listed" {
    ip=$(with_lib local_ip); [ -n "$ip" ] || skip "no network address"
    deploy quiet 'python -m http.server $PORT'; deploy shared 'python -m http.server $PORT'
    deploy stubborn 'python -m http.server $PORT --bind 0.0.0.0'
    "$ROOT/tx" app share shared
    export TX_LOCKDOWN_IP="$ip" TX_LOCKDOWN_PORTS="$APP_PORT_START $((APP_PORT_START + 60))"
    "$ROOT/tx" lockdown >/dev/null 2>&1 || true
    start quiet; start shared; start stubborn
    curl -fs -o /dev/null "http://127.0.0.1:$(port_of quiet)/"      # works on the phone itself
    run "$ROOT/tx" lockdown --check
    echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" != *"'quiet'"* ]] || false
    [[ "$output" == *"✓ $(port_of shared)  app 'shared' (you shared it"* ]] || false
    [[ "$output" == *"! $(port_of stubborn)  app 'stubborn'"* ]] || false
}

@test "lockdown --check: reports SSH passwords and changes nothing" {
    export TX_LOCKDOWN_IP=127.0.0.1 TX_LOCKDOWN_PORTS="1 2"
    echo "publickey,password" > "$METHODS"
    run "$ROOT/tx" lockdown --check
    [ "$status" -ne 0 ]
    [[ "$output" == *"SSH accepts passwords"* ]] || false
    [ ! -e "$TX_USER_CONFIG" ]
    : > "$METHODS"                                        # sshd doesn't answer: not reported as safe
    run "$ROOT/tx" lockdown --check
    [ "$status" -ne 0 ]
    [[ "$output" == *"Couldn't check SSH"* ]] || false
}

@test "app share and private: survive a redeploy, and only that app changes" {
    export APP_BIND=127.0.0.1
    deploy a 'sleep 9'; deploy b 'sleep 9'
    run "$ROOT/tx" app share a
    [ "$status" -eq 0 ]
    deploy a 'sleep 8'
    [ "$(runs a)" = 0 ]; [ "$(runs b)" = 1 ]
    run "$ROOT/tx" app private a
    [[ "$output" == *"tx open a"* ]] || false
    [ "$(runs a)" = 1 ]
}

@test "ssh_login_methods reads what a real sshd offers" {
    PATH="${PATH#"$B":}:/usr/sbin"
    command -v sshd >/dev/null || skip "sshd not installed"
    t="$BATS_TEST_TMPDIR"; ssh-keygen -q -t ed25519 -N '' -f "$t/hk"
    p=$(with_lib "free_port 19400")
    printf 'Port %s\nListenAddress 127.0.0.1\nHostKey %s/hk\nPidFile none\nStrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' "$p" "$t" > "$t/cfg"
    "$(command -v sshd)" -D -e -f "$t/cfg" 2>"$t/log" 3>&- &
    PIDS="$PIDS $!"
    for _ in $(seq 1 30); do with_lib "port_in_use $p" && break; sleep 0.1; done
    with_lib "port_in_use $p" || skip "sshd doesn't run as a normal user here"
    run with_lib "ssh_login_methods 127.0.0.1 $p"
    echo "$output"; cat "$t/log"
    [ "$output" = publickey ]
}

@test "from the Mac: lockdown proves a new login works; open forwards only to localhost" {
    unset TX_LOCKDOWN_LOCAL
    printf '#!/bin/sh\necho Darwin\n' > "$B/uname"; printf '#!/bin/sh\necho "$1" >> "$METHODS.open"\n' > "$B/open"
    cat > "$B/ssh" <<'SSH'
#!/usr/bin/env bash
echo "$*" >> "$METHODS.calls"
case "$*" in
  *"--help"*) exit 0 ;;
  *"--apply"*) touch "$METHODS.applied"; exit 255 ;;     # sshd restart dropped the connection
  *"--check"*) echo CHECKED ;;
  *"tx app port blog"*) echo 8101 ;;
  *"tx sensors port"*) echo 8765 ;;
  *"phone true") [ ! -f "$METHODS.applied" ] || [ -z "$LOCKED_OUT" ] ;;
esac
SSH
    chmod +x "$B/"*
    run "$ROOT/tx" lockdown
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"new login with your key works"*CHECKED* ]] || false
    rm "$METHODS.applied"
    LOCKED_OUT=1 run "$ROOT/tx" lockdown
    [ "$status" -ne 0 ]
    [[ "$output" == *"tx ssh harden --undo"* ]] || false

    run "$ROOT/tx" open blog 3>&-
    [ "$status" -eq 0 ]
    grep -qE -- '-L 127\.0\.0\.1:[0-9]+:127\.0\.0\.1:8101 phone' "$METHODS.calls"
    run "$ROOT/tx" open camera 3>&-
    [[ "$output" == *"/camera"* ]] || false
    run "$ROOT/tx" open 'x;reboot'
    [ "$status" -ne 0 ]
}

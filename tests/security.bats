#!/usr/bin/env bats
# Each test here reproduces a security problem that was found and fixed.

load helpers

setup() {
    isolate
    command -v python3 >/dev/null || skip "python3 needed"
    command -v curl >/dev/null || skip "curl needed"
    PIDS=""
}
teardown() { local p; for p in $PIDS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done; true; }

wait_port() { for _ in $(seq 1 40); do with_lib "port_in_use $1" && return 0; sleep 0.1; done; return 1; }
code() { curl -s --path-as-is -m 5 -o "$BATS_TEST_TMPDIR/body" -w '%{http_code}' "$@"; }

# A camera app that wants user "cam", password "p@ss" ($1 = login or open)
fake_cam() {
    CAM_PORT=$(with_lib "free_port 19100")
    python3 - "$CAM_PORT" "$1" <<'PY' 3>&- &
import base64, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
want = "Basic " + base64.b64encode(b"cam:p@ss").decode()
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if sys.argv[2] == "login" and self.headers.get("Authorization") != want:
            self.send_response(401); self.send_header("WWW-Authenticate", 'Basic realm="cam"'); self.end_headers(); return
        self.send_response(200); self.end_headers(); self.wfile.write(b"VIDEO")
    def log_message(self, *a): pass
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
    PIDS="$PIDS $!"; wait_port "$CAM_PORT"
}

start_api() {   # $1 = stream URL
    API=$(with_lib "free_port 19200"); echo tok > "$BATS_TEST_TMPDIR/token"
    SENSORS_TOKEN_FILE="$BATS_TEST_TMPDIR/token" SENSORS_PORT="$API" SENSORS_BIND=127.0.0.1 SENSORS_ALLOW=stream \
        SENSORS_STREAM_URL="$1" STATE_DIR="$BATS_TEST_TMPDIR/state" ${2:+env $2} \
        python3 "$ROOT/scripts/sensors/server.py" 2>"$BATS_TEST_TMPDIR/api.log" 3>&- &
    PIDS="$PIDS $!"; wait_port "$API"
}

@test "security: the stream relay signs in to the camera app, and never shows the login" {
    fake_cam login
    start_api "http://cam:p%40ss@127.0.0.1:$CAM_PORT/video"
    [ "$(code "http://127.0.0.1:$API/stream?token=tok")" = 200 ]
    grep -q VIDEO "$BATS_TEST_TMPDIR/body"
}

@test "security: a wrong or missing camera login says so without showing the password" {
    fake_cam login
    start_api "http://cam:WRONGPW@127.0.0.1:$CAM_PORT/video"
    [ "$(code "http://127.0.0.1:$API/stream?token=tok")" = 502 ]
    grep -q "refused the login" "$BATS_TEST_TMPDIR/body"
    start_api "http://cam:WRONGPW@127.0.0.1:1/video"
    [ "$(code "http://127.0.0.1:$API/stream?token=tok")" = 502 ]
    grep -q "127.0.0.1:1/video" "$BATS_TEST_TMPDIR/body"
    ! grep -q WRONGPW "$BATS_TEST_TMPDIR/body" "$BATS_TEST_TMPDIR/api.log"
    SENSORS_STREAM_URL="http://cam:WRONGPW@127.0.0.1:1/video" run "$ROOT/tx" config
    [[ "$output" == *"http://127.0.0.1:1/video"* ]] || false
    [[ "$output" != *WRONGPW* ]] || false
}

@test "security: warns when the camera video needs no login, and only then" {
    fake_cam open
    run with_lib "SENSORS_STREAM_URL=http://127.0.0.1:$CAM_PORT/video; warn_open_camera"
    [[ "$output" == *"anyone on this Wi-Fi can watch"* ]] || false
    fake_cam login
    run with_lib "SENSORS_STREAM_URL=http://cam:p%40ss@127.0.0.1:$CAM_PORT/video; warn_open_camera"
    [ -z "$output" ]
}

@test "security: static sites never serve or list hidden files, or links out of the folder" {
    d="$BATS_TEST_TMPDIR/site"; mkdir -p "$d/.git" "$d/files"
    echo SECRET > "$d/.env"; echo SECRET > "$d/.git/config"; echo SECRET > "$BATS_TEST_TMPDIR/outside"
    echo home > "$d/index.html"; echo public > "$d/files/a b.txt"; echo SECRET > "$d/files/.hidden"
    ln -s "$BATS_TEST_TMPDIR/outside" "$d/files/link"; ln -s ../.env "$d/files/env.txt"
    p=$(with_lib "free_port 19300")
    HOST=127.0.0.1 PORT="$p" python3 "$ROOT/scripts/server/static.py" "$d" 2>/dev/null 3>&- &
    PIDS="$PIDS $!"; wait_port "$p"; u="http://127.0.0.1:$p"
    [ "$(code "$u/")" = 200 ]; grep -qx home "$BATS_TEST_TMPDIR/body"
    [ "$(code "$u/files/a%20b.txt")" = 200 ]; grep -qx public "$BATS_TEST_TMPDIR/body"
    for bad in .env %2eenv .git/config .git/ files/.hidden files/link files/env.txt files/../.env ../outside %2e%2e/outside; do
        c=$(code "$u/$bad"); echo "$bad -> $c"
        [ "$c" != 200 ]
        ! grep -q SECRET "$BATS_TEST_TMPDIR/body"
    done
    [ "$(code "$u/files/")" = 200 ]
    grep -q 'a%20b.txt' "$BATS_TEST_TMPDIR/body"
    ! grep -qE 'hidden|link|env.txt' "$BATS_TEST_TMPDIR/body"
}

@test "security: a public tunnel to the camera, video or sensors port is refused" {
    run "$ROOT/tx" tunnel quick 8765
    [ "$status" -ne 0 ]; [[ "$output" == *"camera page and sensors API"* ]] || false
    run "$ROOT/tx" tunnel quick 08765
    [[ "$output" == *"camera page and sensors API"* ]] || false
    SENSORS_STREAM_URL="http://u:p@127.0.0.1:8091/video" run "$ROOT/tx" tunnel quick 8091
    [ "$status" -ne 0 ]; [[ "$output" == *"camera app's video"* ]] || false
    run "$ROOT/tx" tunnel quick 8080                    # fine; stops later, as this isn't Termux
    [[ "$output" == *"inside Termux"* ]] || false
}

@test "security: hardening beats an included file that allows passwords" {
    command -v sshd >/dev/null || PATH="$PATH:/usr/sbin"
    command -v sshd >/dev/null || skip "sshd not installed"
    t="$BATS_TEST_TMPDIR"; ssh-keygen -q -t ed25519 -N '' -f "$t/hk"; mkdir "$t/inc"
    printf 'PasswordAuthentication yes\nKbdInteractiveAuthentication yes\n' > "$t/inc/x.conf"
    printf 'Include %s/inc/*.conf\nHostKey %s/hk\nPasswordAuthentication no\n' "$t" "$t" > "$t/cfg"
    sshd -T -f "$t/cfg" >/dev/null || skip "sshd -T doesn't run here"
    ! with_lib "sshd_refuses_passwords '$t/cfg'"         # looks hardened, isn't
    with_lib "sshd_key_only '$t/cfg'" > "$t/new"
    with_lib "sshd_refuses_passwords '$t/new'"
    with_lib "sshd_key_only '$t/new'" | cmp - "$t/new"   # running it again adds nothing
}

@test "security: the sensors API drops connections that go quiet" {
    start_api "http://127.0.0.1:1/video"
    run python3 - "$ROOT" "$API" <<'PY'
import socket, sys
sys.path.insert(0, sys.argv[1] + "/scripts/sensors")
import server
assert 0 < server.Handler.timeout <= 60
import threading
server.Handler.timeout = 1                              # same code, shorter wait
s = server.ThreadingHTTPServer(("127.0.0.1", 0), server.Handler); s.daemon_threads = True
threading.Thread(target=s.serve_forever, daemon=True).start()
c = socket.create_connection(s.server_address); c.settimeout(8); c.send(b"GET / HTTP/1.1\r\n")
assert c.recv(10) == b"", "still open"
print("closed")
PY
    echo "$output"
    [[ "$output" == *closed* ]] || false
}

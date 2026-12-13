#!/usr/bin/env bats
# Tests for `tx push` with a fake phone: a fake ssh runs commands locally and
# records them; rsync copies into a temp folder that plays the phone's app dir.

load helpers

setup() {
    isolate
    command -v rsync >/dev/null || skip "rsync not installed"
    export PHONE_HOST=fakephone PHONE_APPS="$BATS_TEST_TMPDIR/phone-apps"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B"
    cat > "$B/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in -o|-p|-i|-l) shift 2 ;; -*) shift ;; *) break ;; esac; done
shift
echo "$*" >> "$BATS_TEST_TMPDIR/ssh-calls"
exec bash -c "$*"
EOF
    # the phone's tx: `app dir` answers, everything else is recorded
    cat > "$B/tx" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "app dir" ]; then echo "$PHONE_APPS/$3"; else echo "tx $*" >> "$BATS_TEST_TMPDIR/tx-calls"; fi
EOF
    chmod +x "$B/"*
    export PATH="$B:$PATH"
    P="$BATS_TEST_TMPDIR/My Project"; mkdir -p "$P/node_modules/x" "$P/.git" "$P/src"
    echo '{}' > "$P/package.json"; echo code > "$P/src/a.js"; echo big > "$P/node_modules/x/i.js"
}

@test "push: copies the project without excluded folders, then deploys it" {
    cd "$P"
    run "$ROOT/tx" push --port 9000
    [ "$status" -eq 0 ]
    d="$PHONE_APPS/my-project"
    [ -f "$d/src/a.js" ]
    [ ! -e "$d/node_modules" ]
    [ ! -e "$d/.git" ]
    grep -q "tx app deploy $d my-project --port 9000" "$BATS_TEST_TMPDIR/tx-calls"
}

@test "push: removes files deleted on the Mac but keeps the phone's .tx-app and node_modules" {
    "$ROOT/tx" push "$P" app >/dev/null
    d="$PHONE_APPS/app"
    echo meta > "$d/.tx-app"; mkdir -p "$d/node_modules"; echo dep > "$d/node_modules/dep.js"
    rm "$P/src/a.js"; echo new > "$P/src/b.js"
    "$ROOT/tx" push "$P" app >/dev/null
    [ ! -e "$d/src/a.js" ]
    [ -f "$d/src/b.js" ]
    [ -f "$d/.tx-app" ]
    [ -f "$d/node_modules/dep.js" ]
}

@test "push: bad name and missing folder fail before contacting the phone" {
    run "$ROOT/tx" push "$P" Bad_Name
    [ "$status" -ne 0 ]
    run "$ROOT/tx" push /no/such/dir
    [ "$status" -ne 0 ]
    [ ! -f "$BATS_TEST_TMPDIR/ssh-calls" ]
}

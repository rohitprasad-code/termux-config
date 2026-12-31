#!/usr/bin/env bats
# End-to-end tests for `tx backup` with a fake phone: a fake `ssh` runs commands
# locally, and a temp folder plays the phone's /data/data/com.termux/files.

load helpers

setup() {
    isolate
    command -v rsync >/dev/null || skip "rsync not installed"

    export TX_TERMUX_FILES="$BATS_TEST_TMPDIR/phone"
    export BACKUP_DEST="$BATS_TEST_TMPDIR/mac-backups"
    export BACKUP_HOST=fakephone
    export BACKUP_PATHS="home/.ssh home/.termux home/missing usr/etc/ssh"
    export BACKUP_KEEP=3

    # Fake phone contents
    mkdir -p "$TX_TERMUX_FILES/home/.ssh" "$TX_TERMUX_FILES/home/.termux/boot" \
             "$TX_TERMUX_FILES/home/.termux/.cache" "$TX_TERMUX_FILES/usr/etc/ssh"
    echo "ssh-ed25519 AAAAkey mac" > "$TX_TERMUX_FILES/home/.ssh/authorized_keys"
    echo "boot" > "$TX_TERMUX_FILES/home/.termux/boot/start.sh"
    echo "junk" > "$TX_TERMUX_FILES/home/.termux/.cache/big"
    echo "Port 8022" > "$TX_TERMUX_FILES/usr/etc/ssh/sshd_config"

    # Fake ssh: drop options and the host, run the command locally.
    # A stub `tx` and `getprop`/`whoami` stand in for the phone's commands.
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
    case "$1" in -o|-p|-i|-l) shift 2 ;; -*) shift ;; *) break ;; esac
done
shift   # host
exec bash -c "$*"
EOF
    printf '#!/bin/sh\necho "tx $*" >> "%s/tx-calls"\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/tx"
    printf '#!/bin/sh\necho FakeModel\n' > "$BATS_TEST_TMPDIR/bin/getprop"
    chmod +x "$BATS_TEST_TMPDIR/bin/"*
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

inode() { ls -i "$1" | awk '{print $1}'; }

@test "backup now saves existing paths, skips missing ones and excluded patterns" {
    run "$ROOT/tx" backup now
    [ "$status" -eq 0 ]
    snap="$BACKUP_DEST/latest"
    [ -f "$snap/home/.ssh/authorized_keys" ]
    [ -f "$snap/home/.termux/boot/start.sh" ]
    [ -f "$snap/usr/etc/ssh/sshd_config" ]
    [ ! -e "$snap/home/missing" ]
    [ ! -e "$snap/home/.termux/.cache" ]           # excluded by BACKUP_EXCLUDE
    grep -q "^paths=home/.ssh home/.termux usr/etc/ssh" "$snap/MANIFEST"
    grep -q "tx pkg backup" "$BATS_TEST_TMPDIR/tx-calls"   # package list refreshed first
    # keys inside: only this user may look
    [ "$(ls -ld "$BACKUP_DEST" | cut -c1-10)" = drwx------ ]
    [ "$(ls -ldL "$snap" | cut -c1-10)" = drwx------ ]
    ! ls "$BACKUP_DEST"/*.partial 2>/dev/null
}

@test "second backup hard-links unchanged files and captures changes" {
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    first=$(readlink "$BACKUP_DEST/latest")
    sleep 1
    echo "Port 9000" > "$TX_TERMUX_FILES/usr/etc/ssh/sshd_config"
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    second=$(readlink "$BACKUP_DEST/latest")
    [ "$first" != "$second" ]
    # unchanged file: same inode (shared), changed file: new content
    [ "$(inode "$BACKUP_DEST/$first/home/.ssh/authorized_keys")" = "$(inode "$BACKUP_DEST/$second/home/.ssh/authorized_keys")" ]
    grep -q "Port 9000" "$BACKUP_DEST/$second/usr/etc/ssh/sshd_config"
    grep -q "Port 8022" "$BACKUP_DEST/$first/usr/etc/ssh/sshd_config"
}

@test "only the newest BACKUP_KEEP snapshots are kept" {
    mkdir -p "$BACKUP_DEST"/2020-01-0{1,2,3,4}_000000
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    [ "$(ls -d "$BACKUP_DEST"/20*_* | wc -l | tr -d ' ')" -eq 3 ]
    [ ! -e "$BACKUP_DEST/2020-01-01_000000" ]
    [ ! -e "$BACKUP_DEST/2020-01-02_000000" ]
    [ -d "$BACKUP_DEST/$(readlink "$BACKUP_DEST/latest")" ]
}

@test "restore puts saved files back and leaves other phone files alone" {
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    rm "$TX_TERMUX_FILES/home/.ssh/authorized_keys"
    echo "changed" > "$TX_TERMUX_FILES/home/.termux/boot/start.sh"
    echo "keep me" > "$TX_TERMUX_FILES/home/.ssh/extra"

    run "$ROOT/tx" backup restore --yes
    [ "$status" -eq 0 ]
    grep -q "AAAAkey" "$TX_TERMUX_FILES/home/.ssh/authorized_keys"
    grep -q "^boot$" "$TX_TERMUX_FILES/home/.termux/boot/start.sh"
    [ -f "$TX_TERMUX_FILES/home/.ssh/extra" ]                 # not deleted
    grep -q "tx pkg restore" "$BATS_TEST_TMPDIR/tx-calls"
    [[ "$output" == *"tx setup all"* ]] || false
}

@test "restore without --yes and without an answer changes nothing" {
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    rm "$TX_TERMUX_FILES/home/.ssh/authorized_keys"
    run bash -c "'$ROOT/tx' backup restore </dev/null"
    [ "$status" -ne 0 ]
    [ ! -e "$TX_TERMUX_FILES/home/.ssh/authorized_keys" ]
}

@test "restore of an unknown snapshot fails clearly" {
    run "$ROOT/tx" backup restore 1999-01-01_000000 --yes
    [ "$status" -ne 0 ]
    [[ "$output" == *"No snapshot"* ]] || false
}

@test "backup list shows snapshots and marks the latest" {
    run "$ROOT/tx" backup list
    [[ "$output" == *"No snapshots"* ]] || false
    run "$ROOT/tx" backup now; [ "$status" -eq 0 ]
    run "$ROOT/tx" backup list
    [[ "$output" == *"(latest)"* ]] || false
}

@test "an unreachable phone fails without leaving a partial snapshot" {
    printf '#!/bin/sh\nexit 255\n' > "$BATS_TEST_TMPDIR/bin/ssh"
    run "$ROOT/tx" backup now
    [ "$status" -ne 0 ]
    [[ "$output" == *"reach the phone"* ]] || false
    [ -z "$(ls -A "$BACKUP_DEST" 2>/dev/null)" ]
}

@test "prune_snapshots rejects a bad BACKUP_KEEP" {
    run with_lib "prune_snapshots '$BACKUP_DEST' 0"
    [ "$status" -ne 0 ]
    [[ "$output" == *"BACKUP_KEEP"* ]] || false
}

@test "schedule rejects a bad time" {
    [ "$(uname -s)" = Darwin ] || skip "macOS only"
    run "$ROOT/tx" backup schedule 25:99
    [ "$status" -ne 0 ]
    [[ "$output" == *"HH:MM"* ]] || false
}

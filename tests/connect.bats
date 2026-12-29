#!/usr/bin/env bats
# Tests for `tx connect` with Wi-Fi and Tailscale addresses. A fake ssh "logs in"
# only to the addresses listed in $UP; config questions go to the real ssh.

load helpers

setup() {
    isolate
    REAL_SSH=$(command -v ssh) || skip "ssh needed"
    export REAL_SSH UP="$BATS_TEST_TMPDIR/up" PHONE_ADDRS="$BATS_TEST_TMPDIR/phone-addrs" MAC_ADDRS="$BATS_TEST_TMPDIR/mac-addrs"
    B="$BATS_TEST_TMPDIR/bin"; mkdir -p "$B" "$HOME/.ssh"
    cat > "$B/ssh" <<'SSH'
#!/usr/bin/env bash
[ "$1" = -G ] && exec "$REAL_SSH" -F "$HOME/.ssh/config" "$@"
while [ $# -gt 0 ]; do case "$1" in -o|-p) shift 2 ;; -*) shift ;; *) break ;; esac; done
grep -qx "${1#*@}" "$UP" || exit 255
case "$2" in *addr*) sed 's/^/    inet /; s/$/\/24 scope global/' "$PHONE_ADDRS" ;; esac
exit 0
SSH
    # nc -z -G 1 <ip> <port>
    printf '#!/bin/sh\ngrep -qx "$4" "$UP"\n' > "$B/nc"
    printf '#!/bin/sh\nsed "s/^/\tinet /" "$MAC_ADDRS"\n' > "$B/ifconfig"
    printf '#!/bin/sh\necho Darwin\n' > "$B/uname"
    printf '#!/bin/sh\nexit 1\n' > "$B/ping"
    chmod +x "$B/"*; export PATH="$B:$PATH"
    cat > "$HOME/.ssh/config" <<'CFG'
Include config.d/*.conf
Host other
    HostName 9.9.9.9
Host phone
    HostName 192.168.1.11
    Port 8022
    User u0_a1
Host last
    HostName 8.8.8.8
CFG
    cp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/original"
    printf '192.168.1.11\n100.100.1.2\n' > "$PHONE_ADDRS"
    printf '127.0.0.1\n192.168.1.10\n100.100.1.1\n' > "$MAC_ADDRS"
    printf '192.168.1.11\n100.100.1.2\n' > "$UP"
}

picked() { SHELL=/bin/sh "$REAL_SSH" -F "$HOME/.ssh/config" -G "$1" | awk '/^hostname /{print $2}'; }

@test "connect: saves the Tailscale address; ssh uses Wi-Fi at home and Tailscale away" {
    run "$ROOT/tx" connect
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(picked phone)" = 192.168.1.11 ]
    echo 100.100.1.2 > "$UP"                       # away: Wi-Fi address doesn't answer
    [ "$(picked phone)" = 100.100.1.2 ]
    [ "$(picked other)" = 9.9.9.9 ]
    [ "$(picked last)" = 8.8.8.8 ]
    "$REAL_SSH" -F "$HOME/.ssh/config" -G phone | grep -qx 'user u0_a1'

    # Away from home it's still found, and the Wi-Fi address isn't lost
    cp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/before"
    printf '127.0.0.1\n10.0.0.5\n100.100.1.1\n' > "$MAC_ADDRS"
    run "$ROOT/tx" connect
    [ "$status" -eq 0 ]
    [[ "$output" == *"over Tailscale"* ]] || false
    cmp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/before"
}

@test "connect: a new Wi-Fi address is learned through Tailscale, without duplicate blocks" {
    "$ROOT/tx" connect >/dev/null
    printf '192.168.1.55\n100.100.1.2\n' | tee "$UP" > "$PHONE_ADDRS"
    run "$ROOT/tx" connect
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(picked phone)" = 192.168.1.55 ]
    [ "$(grep -c '^Match' "$HOME/.ssh/config")" -eq 1 ]
    ! grep -q '192.168.1.11' "$HOME/.ssh/config"
}

@test "connect --no-tailscale puts the config back exactly" {
    "$ROOT/tx" connect >/dev/null
    ! cmp -s "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/original"
    "$ROOT/tx" connect --no-tailscale
    cmp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/original"
}

@test "connect: without Tailscale on the Mac nothing changes, and it says how" {
    printf '127.0.0.1\n192.168.1.10\n' > "$MAC_ADDRS"
    run "$ROOT/tx" connect
    [ "$status" -eq 0 ]
    [[ "$output" == *"turn on Tailscale on this Mac"* ]] || false
    cmp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/original"
}

@test "connect: a mobile-network 100.x address that doesn't answer isn't saved" {
    printf '192.168.1.11\n100.70.0.9\n' > "$PHONE_ADDRS"
    run "$ROOT/tx" connect
    [ "$status" -eq 0 ]
    ! grep -q '100.70.0.9' "$HOME/.ssh/config"
}

@test "connect: a HostName set to the Tailscale address by hand is kept as the away address" {
    sed 's/192.168.1.11/100.100.1.2/' "$BATS_TEST_TMPDIR/original" > "$HOME/.ssh/config"
    run "$ROOT/tx" connect
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(picked phone)" = 192.168.1.11 ]
    echo 100.100.1.2 > "$UP"
    [ "$(picked phone)" = 100.100.1.2 ]
}

@test "connect --tailscale: saved only if it works and looks like Tailscale" {
    echo 100.100.1.2 > "$UP"
    run "$ROOT/tx" connect --tailscale 100.100.9.9
    [ "$status" -ne 0 ]
    run "$ROOT/tx" connect --tailscale 192.168.1.2
    [ "$status" -ne 0 ]
    cmp "$HOME/.ssh/config" "$BATS_TEST_TMPDIR/original"
    "$ROOT/tx" connect --tailscale 100.100.1.2
    [ "$(picked phone)" = 100.100.1.2 ]
}

@test "connect: a new alias is added with both addresses" {
    printf '192.168.1.11\n100.100.1.2\n' > "$UP"
    : > "$HOME/.ssh/config"
    run "$ROOT/tx" connect mobile u0_a9
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(picked mobile)" = 192.168.1.11 ]
    echo 100.100.1.2 > "$UP"
    [ "$(picked mobile)" = 100.100.1.2 ]
}

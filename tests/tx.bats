#!/usr/bin/env bats
# Tests for the tx command, the installer, and setup scripts that can run off-phone.

load helpers

setup() { isolate; }

@test "tx help lists the main command groups" {
    run "$ROOT/tx" help
    [ "$status" -eq 0 ]
    for group in setup ssh server tunnel pkg editor doctor connect update; do
        [[ "$output" == *"$group"* ]] || false
    done
}

@test "tx with no arguments shows help" {
    run "$ROOT/tx"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: tx"* ]] || false
}

@test "unknown command fails and shows help" {
    run "$ROOT/tx" nope nothing
    [ "$status" -eq 1 ]
    [[ "$output" == *"Unknown command"* ]] || false
}

@test "every script tx dispatches to exists and is executable" {
    scripts=$(grep -oE '(run|bash "\$S/)[ ]*[a-z/_-]+\.sh' "$ROOT/tx" | grep -oE '[a-z/_-]+\.sh' | sort -u)
    [ -n "$scripts" ]
    for s in $scripts; do
        [ -f "$ROOT/scripts/$s" ] || { echo "missing: scripts/$s"; false; }
        [ -x "$ROOT/scripts/$s" ] || { echo "not executable: scripts/$s"; false; }
    done
}

@test "tx config shows settings and respects overrides" {
    SSH_PORT=2222 run "$ROOT/tx" config
    [ "$status" -eq 0 ]
    [[ "$output" =~ SSH_PORT[[:space:]]+2222 ]] || false
    [[ "$output" =~ HTTP_PORT[[:space:]]+8080 ]] || false
}

@test "tx works when called through a symlink" {
    mkdir -p "$HOME/bin"
    ln -s "$ROOT/tx" "$HOME/bin/tx"
    run "$HOME/bin/tx" config
    [ "$status" -eq 0 ]
    [[ "$output" == *"SSH_PORT"* ]] || false
}

@test "phone-only commands refuse to run off the phone" {
    [ -d /data/data/com.termux ] && skip "running on Termux"
    for cmd in "server status" "server setup" "ssh harden" "pkg backup" "editor patch"; do
        # shellcheck disable=SC2086
        run "$ROOT/tx" $cmd
        [ "$status" -ne 0 ]
        [[ "$output" == *"inside Termux"* ]] || false
    done
}

@test "installer refuses to run off the phone" {
    [ -d /data/data/com.termux ] && skip "running on Termux"
    run bash "$ROOT/install.sh"
    [ "$status" -eq 1 ]
    [[ "$output" == *"for Termux on Android"* ]] || false
}

@test "tunnel without options prints its usage" {
    run "$ROOT/tx" tunnel
    [ "$status" -eq 0 ]
    [[ "$output" == *"tunnel quick"* ]] || false
}

@test "setup dotfiles links files, keeps the user's ssh config, and is safe to re-run" {
    mkdir -p "$HOME/.ssh"
    printf 'Host mybox\n    HostName 10.0.0.1\n' > "$HOME/.ssh/config"
    echo "old zshrc" > "$HOME/.zshrc"

    run "$ROOT/tx" setup dotfiles
    [ "$status" -eq 0 ]
    [ "$(readlink "$HOME/.zshrc")" = "$ROOT/dotfiles/zsh/.zshrc" ]
    ls "$HOME"/.zshrc.bak-* >/dev/null                       # old file backed up
    [ "$(head -1 "$HOME/.ssh/config")" = "Include config.d/*.conf" ]
    grep -q "Host mybox" "$HOME/.ssh/config"                  # user's entry kept
    [ -f "$HOME/.ssh/config.d/termux-config.conf" ]
    [ -f "$TX_USER_CONFIG" ]

    run "$ROOT/tx" setup dotfiles                             # second run
    [ "$status" -eq 0 ]
    [[ "$output" == *"already linked"* ]] || false
    [ "$(grep -c '^Include config.d' "$HOME/.ssh/config")" -eq 1 ]
    [ "$(ls "$HOME"/.zshrc.bak-* | wc -l)" -eq 1 ]           # no extra backups
}

@test "generated user config is all comments (changes nothing by default)" {
    run "$ROOT/tx" setup dotfiles
    [ "$status" -eq 0 ]
    ! grep -vE '^\s*(#|$)' "$TX_USER_CONFIG"
}

@test "defaults.conf only contains settings tx knows about" {
    known=$(bash -c ". '$ROOT/lib/common.sh'; echo \$_TX_VARS")
    for v in $(grep -oE '^[A-Z_]+=' "$ROOT/config/defaults.conf" | tr -d =); do
        [[ " $(echo $known) " == *" $v "* ]] || { echo "$v is in defaults.conf but not in _TX_VARS"; false; }
    done
}

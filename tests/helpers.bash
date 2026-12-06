# Shared setup for bats tests. Every test gets its own HOME, config, state and
# backup folders, so tests never touch the real machine or each other.

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

isolate() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export TX_USER_CONFIG="$HOME/.config/termux-config/config"
    export STATE_DIR="$BATS_TEST_TMPDIR/state"
    export BACKUP_DIR="$BATS_TEST_TMPDIR/backups"
    mkdir -p "$HOME"
    unset SSH_PORT HTTP_PORT HOST_ALIAS IDENTITY_FILE PORT_SEARCH_RANGE _TX_COMMON_LOADED
}

# Run a snippet in a fresh bash with lib/common.sh loaded.
with_lib() {
    bash -c ". '$ROOT/lib/common.sh'; $1"
}

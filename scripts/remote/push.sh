#!/usr/bin/env bash
# Sends a project from the Mac to the phone and runs it there as a tx app:
# copies only what changed (rsync), then builds and (re)starts it.
#
# Usage: tx push [folder] [name] [--port N] [--cmd "start command"] [--watch]
#   folder   defaults to the current folder
#   name     defaults to the folder name
#   --watch  keep running: every save is sent to the phone and the app restarts
#            (a full rebuild when dependencies or Go files change)
# Skips PUSH_EXCLUDE (.git, node_modules, .venv, ...); the phone installs its own dependencies.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
is_termux && die "Run tx push on the Mac. On the phone use: tx app deploy <folder>"

SRC="" NAME="" WATCH=0 DEPLOY_OPTS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --port|--cmd) [ -n "${2:-}" ] || die "$1 needs a value"; DEPLOY_OPTS+=("$1" "$2"); shift 2 ;;
        --watch) WATCH=1; shift ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) die "Unknown option: $1" ;;
        *) if [ -z "$SRC" ]; then SRC="$1"; elif [ -z "$NAME" ]; then NAME="$1"; fi; shift ;;
    esac
done
SRC="${SRC:-.}"
[ -d "$SRC" ] || die "Folder not found: $SRC"
SRC="$(cd "$SRC" && pwd)"
[ -n "$NAME" ] || NAME=$(basename "$SRC" | tr '[:upper:]_. ' '[:lower:]---' | tr -cd 'a-z0-9-')
[[ "$NAME" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "App name must be lowercase letters, digits or '-'"
has rsync || die "rsync not found on the Mac"

EXCLUDES=(--exclude=/.tx-app)
set -f; for e in $PUSH_EXCLUDE; do EXCLUDES+=(--exclude="$e"); done; set +f

q() { printf '%q ' "$@"; }

phone_reach
phone_run 'command -v rsync >/dev/null || pkg install -y rsync >/dev/null 2>&1; command -v rsync >/dev/null' \
    || die "rsync isn't on the phone and couldn't be installed. On the phone: pkg install rsync"
DEST=$(phone_run "tx app dir $NAME") || die "The phone's tx is too old for push. On the phone: tx update"
[ -n "$DEST" ] || die "Couldn't get the app folder from the phone"
phone_run "mkdir -p $(q "$DEST")" || die "Couldn't create $DEST on the phone"

sync() {
    rsync -az --delete "${EXCLUDES[@]}" -e "ssh ${PHONE_SSH_OPTS[*]}" "$SRC/" "$PHONE_HOST:$DEST/" \
        || die "Copying to the phone failed"
}

deploy() { phone_run "tx app deploy $(q "$DEST" "$NAME" "${DEPLOY_OPTS[@]}")"; }

info "Sending $SRC to $PHONE_HOST:$DEST"
sync; ok "Copied"
deploy || die "Deploy failed on the phone. See: ssh $PHONE_HOST tx app logs $NAME"
[ "$WATCH" = 1 ] || exit 0

# ---- watch mode: poll for changed files (no extra tools needed) ----
STAMP=$(mktemp); trap 'rm -f "$STAMP"' EXIT
PRUNE=()
set -f; for e in $PUSH_EXCLUDE; do PRUNE+=(-name "$e" -prune -o); done; set +f
echo; info "Watching $SRC (Ctrl+C to stop)"
while true; do
    sleep "${TX_PUSH_POLL:-2}"
    changed=$(find "$SRC" "${PRUNE[@]}" -type f -newer "$STAMP" -print 2>/dev/null | head -50)
    [ -n "$changed" ] || continue
    touch "$STAMP"
    sync
    if echo "$changed" | grep -qE '(package(-lock)?\.json|requirements\.txt|pyproject\.toml|go\.(mod|sum)|\.go|Procfile)$'; then
        echo "$(date +%T) dependencies or build files changed: rebuilding"
        deploy >/dev/null 2>&1 && ok "Rebuilt and restarted" || warn "Rebuild failed: ssh $PHONE_HOST tx app logs $NAME"
    else
        phone_run "tx app restart $NAME" >/dev/null 2>&1 && ok "$(date +%T) $(echo "$changed" | wc -l | tr -d ' ') file(s) sent, restarted" \
            || warn "Restart failed: ssh $PHONE_HOST tx app logs $NAME"
    fi
done

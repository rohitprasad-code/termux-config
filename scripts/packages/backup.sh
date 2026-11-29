#!/usr/bin/env bash
# Saves the list of packages you installed yourself (not their dependencies).
# Each run writes a new timestamped file, so old backups are never overwritten.
#
# Usage: tx pkg backup [file]
#   Default file: BACKUP_DIR/packages-<timestamp>.txt, also linked as packages-latest.txt

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux
acquire_lock pkg-backup

FILE="${1:-$BACKUP_DIR/packages-$(timestamp).txt}"
mkdir -p "$(dirname "$FILE")"

# apt-mark showmanual lists only explicitly installed packages; fall back to everything
if has apt-mark; then
    apt-mark showmanual 2>/dev/null | sort > "$FILE"
fi
if [ ! -s "$FILE" ]; then
    pkg list-installed 2>/dev/null | awk -F/ 'NR>1{print $1}' | sort > "$FILE"
fi
[ -s "$FILE" ] || die "Could not read the installed package list"

if [ -z "${1:-}" ]; then
    ln -sf "$(basename "$FILE")" "$BACKUP_DIR/packages-latest.txt"
fi
ok "Saved $(wc -l < "$FILE" | tr -d ' ') packages to $FILE"

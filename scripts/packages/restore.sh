#!/usr/bin/env bash
# Reinstalls packages from a backup list. Already-installed packages are skipped.
#
# Usage: tx pkg restore [file]
#   Default file: BACKUP_DIR/packages-latest.txt (from the last `tx pkg backup`)

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux
acquire_lock pkg-restore

FILE="${1:-$BACKUP_DIR/packages-latest.txt}"
[ -f "$FILE" ] || die "Backup not found: $FILE
  Make one with 'tx pkg backup', or pass a file: tx pkg restore path/to/packages.txt"

INSTALLED=$(pkg list-installed 2>/dev/null | awk -F/ 'NR>1{print $1}' | sort)
MISSING=$(grep -vE '^\s*(#|$)' "$FILE" | sort -u | comm -23 - <(echo "$INSTALLED"))

if [ -z "$MISSING" ]; then
    ok "All packages in $FILE are already installed"
    exit 0
fi

info "Installing $(echo "$MISSING" | wc -l | tr -d ' ') missing packages"
pkg update -y >/dev/null 2>&1 || warn "pkg update failed; continuing"
# Install one by one so a single renamed/removed package doesn't stop the rest
FAILED=()
while read -r p; do
    if pkg install -y "$p" >/dev/null 2>&1; then ok "$p"; else FAILED+=("$p"); warn "$p failed"; fi
done <<< "$MISSING"

[ ${#FAILED[@]} -gt 0 ] && warn "Failed: ${FAILED[*]}"
info "Restore complete"

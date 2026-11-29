#!/usr/bin/env bash
# Asks Android for storage permission and creates ~/storage links (shared, dcim, downloads...).
# Usage: tx setup storage

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux

if [ -d "$HOME/storage/shared" ] && [ -r "$HOME/storage/shared" ]; then
    ok "Storage already set up at ~/storage"
    exit 0
fi

info "Requesting Android storage permission (tap Allow on the phone)..."
termux-setup-storage
sleep 3
if [ -d "$HOME/storage/shared" ]; then
    ok "Linked ~/storage (shared, dcim, downloads, ...)"
else
    warn "Not linked yet. If you denied the prompt, enable Storage for Termux in Android settings and re-run."
fi

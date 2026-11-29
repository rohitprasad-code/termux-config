#!/usr/bin/env bash
# Fixes VS Code / Antigravity Remote SSH on Termux:
#   1. "unexpected e_type: 2": swaps the editor's downloaded glibc node for Termux's node
#   2. Broken integrated terminal: points it at your Termux shell
# Existing settings.json values are kept (merged, not overwritten).
#
# Usage: tx editor patch
#   Connect from the editor once first (it will fail), then run this, then reconnect.
#   Re-run after every editor update.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
require_termux
acquire_lock editor-patch

SERVER_ROOTS=("$HOME/.antigravity-server" "$HOME/.vscode-server")

need_pkg node nodejs
NATIVE_NODE=$(command -v node)
ok "Native node: $NATIVE_NODE"

info "Patching editor servers"
PATCHED=0
for root in "${SERVER_ROOTS[@]}"; do
    # Older layouts: <root>/bin/<version>/node ; newer: <root>/cli/servers/*/server/node
    while IFS= read -r node_path; do
        [ -n "$node_path" ] || continue
        if [ "$(readlink "$node_path" 2>/dev/null)" = "$NATIVE_NODE" ]; then
            ok "Already patched: ${node_path#"$HOME"/}"
        else
            ln -sf "$NATIVE_NODE" "$node_path" && ok "Patched: ${node_path#"$HOME"/}"
        fi
        PATCHED=1
    done < <(find "$root/bin" "$root/cli/servers" -maxdepth 3 -name node \( -type f -o -type l \) 2>/dev/null)
done

info "Configuring the integrated terminal"
USER_SHELL="${SHELL:-}"
if [ -z "$USER_SHELL" ] || [ ! -x "$USER_SHELL" ]; then
    for s in zsh bash sh; do [ -x "$PREFIX/bin/$s" ] && { USER_SHELL="$PREFIX/bin/$s"; break; }; done
fi
SHELL_NAME=$(basename "$USER_SHELL")
ok "Shell: $USER_SHELL"

configure_terminal() {
    local file="$1/data/Machine/settings.json"
    mkdir -p "$(dirname "$file")"
    SETTINGS_FILE="$file" TX_SHELL="$USER_SHELL" TX_NAME="termux-$SHELL_NAME" node -e '
        const fs = require("fs"), f = process.env.SETTINGS_FILE;
        let s = {};
        try { s = JSON.parse(fs.readFileSync(f, "utf8")); } catch (e) {
            if (fs.existsSync(f)) fs.copyFileSync(f, f + ".invalid-" + Date.now());
        }
        const name = process.env.TX_NAME;
        s["terminal.integrated.profiles.linux"] = Object.assign({}, s["terminal.integrated.profiles.linux"],
            { [name]: { path: process.env.TX_SHELL, overrideName: true } });
        s["terminal.integrated.defaultProfile.linux"] = name;
        fs.writeFileSync(f, JSON.stringify(s, null, 4) + "\n");
    ' && ok "Updated ${file#"$HOME"/}"
}

for root in "${SERVER_ROOTS[@]}"; do
    [ -d "$root" ] && configure_terminal "$root"
done
if [ ! -d "${SERVER_ROOTS[0]}" ] && [ ! -d "${SERVER_ROOTS[1]}" ]; then
    warn "No editor server folders yet; pre-creating terminal settings for both"
    for root in "${SERVER_ROOTS[@]}"; do configure_terminal "$root"; done
fi

echo
if [ "$PATCHED" = 1 ]; then
    info "Done. Reconnect from the editor. Re-run 'tx editor patch' after each editor update."
else
    warn "No downloaded editor server found to patch."
    echo "  Connect from the editor once (let it fail), then run 'tx editor patch' again."
fi

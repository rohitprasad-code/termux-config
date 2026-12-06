#!/usr/bin/env bash
# Links dotfiles into ~, installs the shared SSH settings, creates your user config,
# and puts the `tx` command on your PATH. Safe to re-run: unchanged links are skipped
# and anything replaced is backed up with a timestamp.
#
# Usage: tx setup dotfiles

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
acquire_lock setup-dotfiles

link() {
    local src="$TX_ROOT/$1" dest="$HOME/$2"
    if [ "$(readlink "$dest" 2>/dev/null)" = "$src" ]; then
        ok "$2 already linked"; return
    fi
    backup_file "$dest"
    mkdir -p "$(dirname "$dest")"
    ln -s "$src" "$dest" && ok "Linked ~/$2"
}

info "Linking dotfiles"
link dotfiles/zsh/.zshrc .zshrc
link dotfiles/zsh/.p10k.zsh .p10k.zsh

info "Installing SSH settings"
mkdir -p "$HOME/.ssh/config.d" "$HOME/.ssh/sockets"
chmod 700 "$HOME/.ssh" "$HOME/.ssh/sockets"
install -m 600 "$TX_ROOT/dotfiles/ssh/config" "$HOME/.ssh/config.d/termux-config.conf"
ok "Installed $HOME/.ssh/config.d/termux-config.conf"

SSH_CONFIG="$HOME/.ssh/config"
INCLUDE_LINE="Include config.d/*.conf"
touch "$SSH_CONFIG"; chmod 600 "$SSH_CONFIG"
if grep -qxF "$INCLUDE_LINE" "$SSH_CONFIG"; then
    ok "Include line already in ~/.ssh/config"
else
    # Include must come before any Host block, so prepend it
    { echo "$INCLUDE_LINE"; echo; cat "$SSH_CONFIG"; } > "$SSH_CONFIG.tmp" && mv "$SSH_CONFIG.tmp" "$SSH_CONFIG"
    chmod 600 "$SSH_CONFIG"
    ok "Added '$INCLUDE_LINE' to ~/.ssh/config"
fi

info "User config"
if [ -f "$TX_USER_CONFIG" ]; then
    ok "$TX_USER_CONFIG exists (kept)"
else
    mkdir -p "$(dirname "$TX_USER_CONFIG")"
    {
        echo "# Your overrides for termux-config. Uncomment and change what you need."
        echo "# Defaults: $TX_ROOT/config/defaults.conf"
        echo
        grep -E '^(# ---|[A-Z_]+=)' "$TX_ROOT/config/defaults.conf" | sed -E 's/^([A-Z_]+=)/# \1/'
    } > "$TX_USER_CONFIG"
    ok "Created $TX_USER_CONFIG"
fi

info "Putting 'tx' on your PATH"
if is_termux; then BIN_DIR="$PREFIX/bin"; else BIN_DIR="$HOME/.local/bin"; fi
mkdir -p "$BIN_DIR"
if [ "$(readlink "$BIN_DIR/tx" 2>/dev/null)" = "$TX_ROOT/tx" ]; then
    ok "tx already linked"
elif [ -e "$BIN_DIR/tx" ]; then
    warn "$BIN_DIR/tx exists and isn't ours; left it alone. Run $TX_ROOT/tx directly."
else
    ln -s "$TX_ROOT/tx" "$BIN_DIR/tx" && ok "Linked $BIN_DIR/tx"
fi
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) warn "$BIN_DIR is not on your PATH";; esac

echo
info "Done. Restart your shell (or run: exec \$SHELL)."

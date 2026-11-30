#!/usr/bin/env bash
# Installs zsh, Oh My Zsh, Powerlevel10k and the plugins .zshrc uses, fixes
# gitstatus, and makes zsh the default shell. Skips anything already installed.
#
# Usage: tx setup zsh
#   Your .zshrc is kept (Oh My Zsh's installer is told not to replace it);
#   `tx setup dotfiles` links the repo's .zshrc and .p10k.zsh.

. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/lib/common.sh"
acquire_lock setup-zsh

ZSH_DIR="${ZSH:-$HOME/.oh-my-zsh}"
CUSTOM="${ZSH_CUSTOM:-$ZSH_DIR/custom}"
P10K_DIR="$CUSTOM/themes/powerlevel10k"

info "Packages"
if is_termux; then
    MISSING=()
    for p in zsh git curl wget tree; do has "$p" || MISSING+=("$p"); done
    if [ ${#MISSING[@]} -gt 0 ]; then
        pkg install -y "${MISSING[@]}" >/dev/null || die "Failed to install ${MISSING[*]}"
        ok "Installed ${MISSING[*]}"
    else
        ok "zsh git curl wget tree already installed"
    fi
else
    for p in zsh git curl; do has "$p" || die "$p is missing (install it with Homebrew)"; done
    ok "zsh git curl present"
fi

info "Oh My Zsh"
if [ -d "$ZSH_DIR" ]; then
    ok "Already installed at $ZSH_DIR"
else
    # Unattended: don't switch shell, don't start zsh, keep the existing .zshrc
    RUNZSH=no CHSH=no KEEP_ZSHRC=yes ZSH="$ZSH_DIR" sh -c \
        "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended \
        >/dev/null 2>&1 || die "Oh My Zsh install failed (check your internet connection)"
    ok "Installed"
fi

clone() {
    local url="$1" dest="$2" name; name=$(basename "$dest")
    if [ -d "$dest/.git" ]; then
        ok "$name already installed"
    else
        git clone -q --depth=1 "$url" "$dest" || die "Could not clone $name"
        ok "Installed $name"
    fi
}

info "Theme and plugins"
clone https://github.com/romkatv/powerlevel10k.git "$P10K_DIR"
clone https://github.com/zsh-users/zsh-autosuggestions.git "$CUSTOM/plugins/zsh-autosuggestions"
clone https://github.com/zsh-users/zsh-syntax-highlighting.git "$CUSTOM/plugins/zsh-syntax-highlighting"

# A standalone ~/powerlevel10k sourced from .zshrc would load the theme twice
if [ -d "$HOME/powerlevel10k" ] && grep -q 'source ~/powerlevel10k/powerlevel10k.zsh-theme' "$HOME/.zshrc" 2>/dev/null; then
    warn "Your .zshrc also sources ~/powerlevel10k; remove that line (the theme loads via Oh My Zsh)."
fi

info "gitstatus (git info in the prompt)"
# p10k downloads a prebuilt gitstatusd on first start; doing it now surfaces errors here
# instead of the "[ERROR]: gitstatus failed to initialize" message in a new shell.
GS_INSTALL="$P10K_DIR/gitstatus/install"
if [ -x "$GS_INSTALL" ]; then
    if "$GS_INSTALL" >/dev/null 2>&1 || "$GS_INSTALL" -f >/dev/null 2>&1; then
        ok "gitstatusd ready"
    else
        warn "gitstatusd download failed. Usually network/proxy related. Retry later with:"
        echo "      $GS_INSTALL -f"
        echo "      Or add 'POWERLEVEL9K_DISABLE_GITSTATUS=true' to ~/.zshrc to hide git info and silence the error."
    fi
else
    warn "gitstatus installer not found in $P10K_DIR"
fi

info "Default shell"
if [ "$(basename "${SHELL:-}")" = "zsh" ]; then
    ok "zsh is already the default"
elif is_termux; then
    chsh -s zsh && ok "zsh set as default (takes effect in a new session)"
else
    warn "Default shell isn't zsh. Change it with: chsh -s \$(command -v zsh)"
fi

echo
info "Done. Next: tx setup dotfiles (links .zshrc/.p10k.zsh), then restart Termux."

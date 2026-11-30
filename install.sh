#!/usr/bin/env bash
# One-line setup for Termux. Installs what's missing, updates what's there.
# Safe to run again anytime.
#
#   curl -fsSL https://raw.githubusercontent.com/rohitprasad-code/termux-config/main/install.sh | bash
#
# Options (env vars):
#   TX_DIR=~/termux-config   where to clone the repo
#   TX_BRANCH=main           branch to use
#   TX_SKIP_SETUP=1          only clone/update the repo, don't run setup

# Everything is inside main() so bash reads the whole script before running it
# (needed when piped from curl).
main() {
    set -e
    local repo="https://github.com/rohitprasad-code/termux-config.git"
    local dir="${TX_DIR:-$HOME/termux-config}"
    local branch="${TX_BRANCH:-main}"

    if [ -z "${PREFIX:-}" ] || [ ! -d /data/data/com.termux ]; then
        echo "✗ This installer is for Termux on Android."
        echo "  On a Mac, clone the repo and use ./tx ssh trust / ./tx ssh keygen."
        exit 1
    fi

    echo "==> Base packages"
    local missing=()
    for p in git openssh; do
        case "$p" in openssh) command -v sshd >/dev/null || missing+=("$p") ;;
                     *)       command -v "$p" >/dev/null || missing+=("$p") ;; esac
    done
    if [ ${#missing[@]} -gt 0 ]; then
        pkg update -y
        pkg install -y "${missing[@]}"
    else
        echo "  ✓ git and openssh already installed"
    fi

    echo "==> Repository"
    if [ -d "$dir/.git" ]; then
        if git -C "$dir" pull --ff-only -q origin "$branch"; then
            echo "  ✓ Updated $dir"
        else
            echo "  ! Couldn't fast-forward $dir (local changes?). Using it as is."
        fi
    elif [ -e "$dir" ]; then
        echo "✗ $dir exists but isn't a git checkout. Move it, or set TX_DIR."
        exit 1
    else
        git clone -q --branch "$branch" "$repo" "$dir"
        echo "  ✓ Cloned to $dir"
    fi
    chmod +x "$dir/tx"

    if [ "${TX_SKIP_SETUP:-}" = 1 ]; then
        echo "==> Skipping setup (TX_SKIP_SETUP=1). Run: $dir/tx setup all"
        exit 0
    fi

    # Give setup steps the real terminal (stdin is the curl pipe otherwise)
    if [ -r /dev/tty ]; then
        "$dir/tx" setup all </dev/tty
    else
        "$dir/tx" setup all </dev/null
    fi

    cat <<EOF

==> Setup finished. Next steps:
  1. Restart Termux (loads zsh and the tx command).
  2. passwd                      set a password, used once by the Mac
  3. tx ssh info                 shows how to connect from the Mac
  4. On the Mac: ./tx ssh trust <user@ip>
  5. tx ssh harden               key-only login
  6. tx doctor                   checks everything, including the Android-side steps

To update later (adds anything new, skips what's done): tx update
EOF
}

main "$@"

# Termux Configuration

This repository contains terminal configuration files, including ZSH, Powerlevel10k, and SSH settings specifically tailored for **Termux on Android**.

## Prerequisites

Before running the installation, ensure you have the required packages installed in Termux:

```bash
pkg update && pkg upgrade
pkg install zsh git curl openssh termux-api
```

## Setup Instructions

Simply run the installation script from this directory to symlink these dotfiles into your Termux home directory (`~`).

```bash
./termux-install.sh
```

### Zsh & Powerlevel10k

The installation assumes you have [Oh My Zsh](https://ohmyz.sh/) installed.
If not, install it via:

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
```

To install the Powerlevel10k theme:

```sh
git clone --depth=1 https://github.com/romkatv/powerlevel10k.git ${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}/themes/powerlevel10k
```

Change your default shell to Zsh (Termux-specific fix if `chsh` gives issues):

```bash
chsh -s zsh
```

After installation, restarting your terminal should load the new configuration. You can reconfigure Powerlevel10k anytime by running `p10k configure`.

### Wakelock Management

Wakelocks keep Termux running in the background, which is essential if you are running an SSH server or downloading large files.
You can easily toggle this with the provided ZSH aliases:
- Run `wlock` to acquire a wakelock.
- Run `wulock` to release it.

### Storage Integration

To easily access your phone's storage (DCIM, Downloads, etc.) from within Termux, run:
```bash
./termux-storage-setup.sh
```
This will prompt Android for storage permissions and create symlinks in `~/storage`.

### Package Backup & Restore

Easily backup and restore your installed Termux packages, useful when switching devices.

```bash
# Backup list of installed packages to packages.txt
./termux-backup-packages.sh

# Restore packages from packages.txt
./termux-restore-packages.sh
```

### SSH Setup

The included `ssh/config` contains a template for connecting **from your phone** to another device (like your Mac or GitHub).
You will need to generate an SSH key on your phone and copy the public key to the remote server.

```bash
# Generate a new SSH key
ssh-keygen -t rsa -b 4096

# Show your public key so you can copy it to your Mac's ~/.ssh/authorized_keys
cat ~/.ssh/id_rsa.pub
```

### Connecting to Termux from outside

If you need to SSH _into_ your phone from your Mac, Termux runs its SSH daemon on port 8022.
To easily find your connection command, I have included helper scripts:

**Option 1: Direct SSH Command**

```bash
# On your phone in Termux, run:
./termux-ssh.sh

# This will automatically start sshd and generate a string like:
# ssh -p 8022 u0_a123@192.168.1.50
```

Simply copy and paste that generated command into your Mac to connect.

**Option 2: SSH Config Block (Recommended)**

```bash
# On your phone in Termux, run:
./termux-ssh-config.sh
```

This will generate the exact configuration block for your phone (e.g. `Host u0_a123`, `HostName 192.168.1.50`, `Port 8022`). You can copy and paste this block directly into your Mac's `~/.ssh/config` file. Once saved, you can connect from your Mac instantly by just typing `ssh u0_a123`.

You must also run `passwd` on your phone first to create a password if you aren't using keys.

**(New) Option 3: Automated Passwordless SSH (Mac to Termux)**

To completely automate logging in without a password, use the included setup script from your Mac terminal:

```bash
# On your Mac, run:
./termux-ssh-trusted.sh <termux_ip> <password>
```

This script will automatically copy your Mac's public SSH key into Termux's `authorized_keys` file, allowing seamless, passwordless logins moving forward.

_(Note: If you want to connect TO Termux from your Mac, run `sshd` in Termux to start the server on port 8022.)_

`termux-ssh-config.sh` also accepts a custom host alias and key path:

```bash
./termux-ssh-config.sh 1plus
IDENTITY_FILE=~/.ssh/id_ed25519 ./termux-ssh-config.sh
```

### Hardening SSH (key-only login)

Once passwordless login from your Mac works, disable password logins:

```bash
./termux-harden.sh
```

It refuses to run if `~/.ssh/authorized_keys` is empty, backs up `sshd_config` to `sshd_config.bak`, and prints the undo command. Keep your current session open and test a new one before disconnecting.

## Running Termux as a Server

### Always-on setup

```bash
./termux-server-setup.sh
```

This installs `termux-services`, `termux-api`, `cronie`, `tmux` and `htop`, enables `sshd` and `crond` as services that restart if they crash, creates a Termux:Boot script at `~/.termux/boot/start-server.sh`, and takes a wakelock.

Manual steps on the phone:
1. Install **Termux:Boot** from F-Droid and open it once.
2. Set battery usage to **Unrestricted** for Termux and Termux:Boot.

If a service isn't found on the first run, restart Termux and run the script again.

```bash
sv status sshd        # check a service
sv restart sshd       # restart it
sv-disable crond      # stop it starting automatically
tail -f $PREFIX/var/log/sv/<service>/current   # logs
```

### Remote access (tunnels)

```bash
./termux-tunnel.sh quick 8080        # temporary public trycloudflare.com URL, no account
./termux-tunnel.sh install <TOKEN>   # permanent Cloudflare Tunnel as a service
./termux-tunnel.sh remove            # remove the permanent tunnel
./termux-tunnel.sh tailscale         # private access from anywhere (recommended for SSH)
```

- Use **Tailscale** for SSH so port 8022 is never public. Install the Android app and the Mac app, sign in to both, and use the phone's `100.x.x.x` IP.
- Use **Cloudflare Tunnel** for web apps. Get a token from Cloudflare dashboard > Zero Trust > Networks > Tunnels > Create tunnel, then add a Public Hostname such as `app.yourdomain.com` → `http://localhost:8080`. `install` needs `termux-server-setup.sh` to have run first.
- Anyone with a `quick` URL can reach that port while it's running.

### Status dashboard

```bash
./termux-status.sh
watch -n 5 ./termux-status.sh   # live refresh (may need: pkg install procps)
```

Shows device and uptime, Wi-Fi and Tailscale IPs, battery level and temperature (red at 40°C+), RAM and disk, service states, listening ports, and wakelock.

_Termux can't bind ports below 1024 and has no root or Docker. Use ports like 8080, and a tunnel if you need a public URL._

### VS Code / Antigravity Remote SSH Native Fix

Out of the box, VS Code / Antigravity Remote SSH will **fail** to connect to Termux with an `"unexpected e_type: 2"` error. This is because the editor tries to download a standard Linux (glibc) version of Node.js to run its backend server, which Android natively rejects.

Additionally, once connected, the **integrated terminal won't work** because Termux uses non-standard shell paths (e.g., `/data/data/com.termux/files/usr/bin/zsh` instead of `/bin/zsh`).

To fix **both issues**, we have provided an automated script:

1. On your Mac, try to connect to Termux via your editor's "Remote SSH" connection AT LEAST ONCE. It will inevitably fail. **This is expected!** It needs to fail so that it leaves its downloaded server files on your phone.
2. Go back to your phone (via terminal SSH or natively) and run the patch script:
   ```bash
   ./termux-antigravity-patch.sh
   ```
3. The script will:
   - Find the broken server and swap in Termux's native `nodejs`
   - **Configure the integrated terminal** to use your Termux shell (auto-detected)
4. Try to connect from your Mac again. The editor will connect and the terminal will work!

_(Note: Every time your editor gets an app update, it will download a new server, and you will need to repeat this process.)_

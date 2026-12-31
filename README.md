# Termux Configuration

[![CI](https://github.com/rohitprasad-code/termux-config/actions/workflows/ci.yml/badge.svg)](https://github.com/rohitprasad-code/termux-config/actions/workflows/ci.yml)

Dotfiles and scripts that turn **Termux on Android** into a small always-on server you can SSH into from your Mac. Everything runs through one command, `tx`.

## Layout

```
termux-config/
├── tx                      # the one command: tx <group> <action>
├── config/defaults.conf    # every default value, documented
├── lib/common.sh           # shared helpers: config, locks, free ports, IPs, services
├── dotfiles/
│   ├── zsh/                # .zshrc, .p10k.zsh (linked into ~)
│   └── ssh/config          # shared SSH options (installed to ~/.ssh/config.d/)
└── scripts/
    ├── doctor.sh           # tx doctor
    ├── selftest.sh         # tx selftest
    ├── setup/              # dotfiles, storage
    ├── ssh/                # info, trust, keygen, harden
    ├── server/             # setup, status, serve, tunnel
    ├── packages/           # backup, restore
    └── editor/             # VS Code / Antigravity patch
```

Your own files live outside the repo, so `git pull` never conflicts with them:

| What | Where |
|---|---|
| Your settings | `~/.config/termux-config/config` |
| Backups (package lists, sshd_config) | `~/.local/share/termux-config/backups/` |
| Locks for running tasks | `$TMPDIR/termux-config/` |

## Required before you start

On the **phone**:
1. **Termux from F-Droid** (or GitHub). The Play Store build is outdated, and add-ons must come from the same source as Termux.
2. **Termux:API** app and **Termux:Boot** app, from the same source. Open Termux:Boot once.
3. **Battery: Unrestricted** for Termux and Termux:Boot (Android Settings > Apps).
4. `pkg install git openssh`, then `passwd` to set a password (needed once, to copy your Mac's key).

On the **Mac**: nothing beyond the built-in `ssh` / `ssh-copy-id`.

Optional: Tailscale (phone + Mac) for SSH from anywhere, and a Cloudflare account for a permanent public URL.

Run `tx doctor` anytime. It checks all of the above and tells you how to fix anything missing.

## First-time setup

**On the phone**, paste one line into Termux:
```bash
curl -fsSL https://raw.githubusercontent.com/rohitprasad-code/termux-config/main/install.sh | bash
```

It installs git and openssh, clones the repo to `~/termux-config` (or updates it if it's already there), and runs `tx setup all`: zsh, dotfiles, storage access and always-on services. Anything already set up is skipped, so it's safe to run again. Then restart Termux and run:

```bash
passwd          # set a password, used once in the next step
tx ssh info     # prints the connect command and the Mac's ~/.ssh/config block
```

Installer options: `TX_DIR=~/somewhere` changes the folder, `TX_SKIP_SETUP=1` only clones.

**On the Mac** (clone the repo there too):
```bash
./tx ssh trust u0_a123@192.168.1.50    # values from `tx ssh info`; asks the phone password once
```

**Back on the phone:**
```bash
tx ssh harden     # key-only login from now on (undo: tx ssh harden --undo)
tx doctor
```

## Commands

| Command | What it does | Defaults |
|---|---|---|
| `tx setup all` | zsh + dotfiles + storage + server setup | |
| `tx setup zsh` | install zsh, Oh My Zsh, Powerlevel10k, plugins; fix gitstatus | |
| `tx setup dotfiles` | link zsh configs, install SSH options, create your config, put `tx` on PATH | |
| `tx setup storage` | grant storage access, create `~/storage` links | |
| `tx connect [alias] [user]` | **Mac**: if the phone's IP changed, find it on the network and update `~/.ssh/config`; saves its Tailscale address too | alias `phone` |
| `tx ssh info [alias]` | start sshd, print connect command + config block (Wi-Fi and Tailscale) | alias `termux-<model>`, port 8022 |
| `tx ssh trust <user@ip\|alias> [port]` | **Mac**: copy your key to the phone | port 8022; key `id_ed25519` → `id_rsa` → creates one |
| `tx ssh keygen [type]` | create a key if missing, print + copy the public key | `ed25519` |
| `tx ssh harden [--undo]` | key-only SSH login | |
| `tx server setup` | auto-restarting services, start on boot, wake lock | services `sshd crond` |
| `tx server status` | dashboard: IPs, battery, RAM/disk, services, ports, running tasks | |
| `tx server serve [dir] [port]` | share a folder over HTTP | `~/storage/shared/Download`; first free port from 8080 |
| `tx lockdown [--check]` / `--undo` | key-only SSH, apps and sensors private, list what's still open (also from the Mac) | |
| `tx app share <name>` / `private <name>` | open one app to your Wi-Fi / keep it on the phone | follows `APP_BIND` |
| `tx open camera\|<app>\|<port>` (Mac) | open a page from the phone in the browser, through SSH | |
| `tx tunnel quick [port]` | temporary public `trycloudflare.com` URL | port 8080 |
| `tx tunnel install <TOKEN> [name]` | permanent Cloudflare Tunnel as a service | name `main` |
| `tx tunnel remove [name]` / `list` / `tailscale` | manage tunnels / Tailscale guide | |
| `tx pkg backup [file]` | save installed packages, timestamped | `backups/packages-<time>.txt` |
| `tx pkg restore [file]` | install only the missing packages | latest backup |
| `tx editor patch` | fix VS Code / Antigravity Remote SSH | |
| `tx doctor` | check required pieces | |
| `tx selftest [--quick]` | try the real features and print pass/fail; on the phone or from the Mac | |
| `tx config` | show settings in effect | |
| `tx update [--pull-only]` | pull the latest repo, then install anything new (finished steps are skipped) | |

Services: `sv status <name>`, `sv restart <name>`, logs in `$PREFIX/var/log/sv/<name>/current`.

### Access from anywhere

1. Install [Tailscale](https://tailscale.com/download) on the phone and the Mac, signed in with the same account.
2. At home, with Termux open, run `tx connect` on the Mac once.

From then on `ssh phone` and every `tx` command that uses it go over Wi-Fi when the phone answers
there, and over Tailscale otherwise (about a second slower to connect). VS Code Remote SSH follows
too. The choice is a small marked block in `~/.ssh/config`, just above `Host phone`.

- Not at home? `tx connect --tailscale 100.x.y.z` saves the address shown in the Tailscale app.
- `tx connect --no-tailscale` removes the block.
- Web pages don't use the SSH config: away from home, open `http://100.x.y.z:<port>`.
- `tx camera` and `tx headless` use Wireless debugging, so use them on the same Wi-Fi.

### Self-test

`tx doctor` checks that things are installed. `tx selftest` checks that they work, by using them:

```bash
tx selftest           # on the phone, or on the Mac (adds SSH and backup checks, then runs the phone's tests)
tx selftest --quick   # services only: starts nothing, uses no hardware
```

- **Services:** sshd, the service manager, every enabled service, the watchdog
- **Apps:** deploys a throwaway app, opens it, crashes it to see it restart, builds a status page, removes it
- **Hardware:** a private copy of the sensors API (battery, wrong token refused, photo, torch) and a notification
- **From the Mac:** passwordless SSH, and a one-file trial backup into a temp folder

Everything it makes is deleted afterwards. The torch blinks once. It doesn't test sending SMS, speech, tunnels, `tx headless` or `tx camera`. It exits with 1 if anything failed.

## Settings and defaults

Every value has a default in [`config/defaults.conf`](config/defaults.conf). Override in two ways:

```bash
# Permanently: uncomment lines in ~/.config/termux-config/config
SSH_PORT=2222

# For one command:
HTTP_PORT=3000 tx server serve
```

Precedence: **environment variable > your config file > defaults**. `tx config` shows what's in effect.

## No collisions

- **One run per task:** each script takes a lock, so running the same task twice (say, from two SSH sessions) stops the second with the PID of the first. Locks from crashed runs are detected and cleared.
- **Free ports:** `serve` picks the first free port from `HTTP_PORT` upward, and names the port if you ask for a busy one.
- **One sshd:** if runit manages sshd, scripts use `sv` instead of starting a second copy.
- **Your files are never overwritten:** dotfiles are backed up with a timestamp before linking, SSH options go in `~/.ssh/config.d/` behind an `Include` line, and the editor patch merges `settings.json` instead of replacing it.
- **Several tunnels:** each `tx tunnel install ... <name>` is its own service.
- **Safe to re-run:** every setup step skips work that's already done.

## Running real servers on the phone

**1. Make Android leave Termux alone (once, from the Mac).** Android 12+ kills
Termux's background processes; `tx headless` turns that off over Wireless
debugging, with no root. On the phone: Settings > Developer options > Wireless debugging.

```bash
tx headless pair 192.168.1.11:37123 123456   # first time: ip:port and code from "Pair device with pairing code"
tx headless                                   # apply
tx headless status                            # check; `tx headless undo` reverts everything
```

It disables the phantom process killer, exempts Termux, Termux:Boot and Termux:API from
battery optimisation, keeps the phone awake while charging and turns off animations.
List apps to disable in `HEADLESS_DISABLE_APPS`. Original values are saved on the Mac for `undo`.

**2. Deploy your apps (on the phone).** Each app becomes a runit service: free port,
restarts on crash, starts on boot, own logs.

```bash
tx app deploy https://github.com/you/my-api        # Node, Python or Go: detected and built
tx app deploy ~/code/site web                 # a folder with index.html; hidden files aren't served
tx app list
tx app logs my-api -f
tx app update my-api                                # git pull, rebuild, restart
tx tunnel quick 8100                                # public URL
```

Start command order: `--cmd`, Procfile `web:`, `npm start`, Go binary, `app.py`/`main.py`/`server.py`/`manage.py`.
Apps get `$PORT` and `HOST=0.0.0.0`; a `.env` file in the app folder is loaded. Python deps go in a `.venv`.
A redeploy keeps the app's port, so URLs don't change.

**Health checks.** The watchdog checks every running app each round. By default it checks
that the app's port answers; give it a path to require an HTTP 2xx/3xx instead. After
`HEALTH_FAILS` (3) failures in a row the app is restarted and you get a notification. New
starts get `HEALTH_GRACE` (30s) to boot. Status shows in `tx app list` and `tx dash`.

```bash
tx app deploy ~/code/api --health /health   # or later: tx app health api /health
tx app health api                           # show the check and probe now
tx app health api off                       # (or "port" to go back to the default)
```

**From the Mac** you don't need the code on GitHub or to SSH in:

```bash
cd ~/code/my-api && tx push            # copy to the phone (only changed files) and run it
tx push . api --watch                  # every save is sent and the app restarts
tx dash                                # live dashboard: battery, temp, memory, services, app URLs
```

`tx push` skips `PUSH_EXCLUDE` (.git, node_modules, .venv...); the phone installs its own
dependencies. In `--watch` mode a change to package.json, requirements.txt, go files or the
Procfile triggers a full rebuild; anything else just restarts the app.

**3. Watchdog.** Started by `tx server setup` and on boot. Every 60s it restarts runsvdir if
Android killed it, brings back any enabled service that stopped, restarts sshd if its port
stops answering, re-takes the wake lock, and notifies you when the battery is hot or storage
is above 95%. `tx watchdog status`, `tx watchdog log`.

## Phone hardware as an API

`tx sensors start` runs a small HTTP API (port 8765) over Termux:API, so your apps or the
Mac can use the phone's hardware. Needs the Termux:API app; Android asks for each
permission (camera, location, SMS) the first time.

```bash
tx sensors call battery                        # works on the phone or the Mac
tx sensors call location provider=gps
tx sensors call photo camera=1 > selfie.jpg
tx sensors call torch on=true
tx sensors call say text="deploy finished"
tx sensors call notify title=Backup text=done
```

From any app or script: `curl -H "Authorization: Bearer $TOKEN" http://<phone>:8765/battery`
(`tx sensors token`, `tx sensors url`). `GET /` lists endpoints.

Safety: every call needs the token (`tx sensors token --rotate` replaces it). Only
endpoints in `SENSORS_ALLOW` are served; **SMS reading and sending are off** until you add
`sms_read` / `sms_send` and run `tx sensors restart`. Set `SENSORS_BIND=127.0.0.1` to allow
only apps on the phone. Use it over Wi-Fi or Tailscale, not a public tunnel.

### Live camera video on the Mac

`tx sensors` takes single photos. For live video, `tx camera` opens the phone's camera in a
window on the Mac using [scrcpy](https://github.com/Genymobile/scrcpy), over the same
Wireless debugging connection as `tx headless` (no app on the phone). Needs Android 12+.

```bash
brew install scrcpy
tx camera                              # back camera
tx camera front --size 1280 --fps 30
tx camera --record clip.mp4            # watch and save
tx camera --record night.mp4 --no-view # save only; Ctrl+C to stop
tx camera --list                       # cameras and sizes
tx camera -- --orientation=90          # pass any other scrcpy option
```

### Motion alerts, timelapse and a live stream

**Motion alerts** turn the phone into a security camera. Every 10s it takes a photo and
compares it with the last one; when more than 3% of the picture changes it saves the photo
to `~/motion/<date>/`, shows a notification with it, and posts it to `MOTION_WEBHOOK`.

```bash
tx motion start                       # on the phone (installs python-pillow if needed)
tx motion status | log | list         # also work from the Mac
tx motion pull                        # Mac: copy the photos to ~/Pictures/phone-motion
```

Alerts anywhere: set `MOTION_WEBHOOK=https://ntfy.sh/<long-secret-topic>` and subscribe
to the topic in the ntfy app; each alert arrives with its photo. Tune `MOTION_THRESHOLD`
(lower = more sensitive) and `MOTION_COOLDOWN`. Photos may play the shutter sound: use silent mode.

**Record on motion**: with `--video`, each movement is also saved as an MP4 clip that starts
3 seconds *before* it and ends 5 seconds after it stops (60s at most, then a new clip starts):

```bash
tx motion start --video               # on the phone; installs ffmpeg if needed
tx motion start --photo               # back to photos only
```

It watches the IP Webcam app's video (set up as in "Live stream URL" below), so keep that
app's server running; you can watch the live view at the same time. The app holds the camera,
so `/photo` and timelapse usually won't work meanwhile. Clips are listed on the camera page and
copied by `tx motion pull`. `MOTION_COOLDOWN` limits alerts, not clips. Change the lengths with
`MOTION_CLIP_BEFORE`, `MOTION_CLIP_AFTER` and `MOTION_CLIP_MAX`. Photos and clips are deleted
after `MOTION_KEEP_DAYS` (7), and oldest first above `MOTION_MAX_MB` (2000). Constant video
warms the phone up and uses battery: lower the resolution in IP Webcam if it gets hot.

**Timelapse**:

```bash
tx timelapse start garden --every 30s --for 8h   # runs in the background
tx timelapse list
tx timelapse make garden                         # MP4 with ffmpeg (24 fps)
tx timelapse pull garden                         # Mac: save to ~/Movies
```

Motion alerts, timelapse and `/photo` share the camera and take turns, so they can run together.

**Live stream URL** (for browsers, VLC or apps): install the free IP Webcam app, set its port
to 8090 and start its server. `GET /stream` on the sensors API relays that video, so it's
only reachable with your token: `http://<phone>:8765/stream?token=<token>`
(`tx sensors url` prints it).

**Set a login in IP Webcam** (in its settings, before starting the server). The app listens on the whole
Wi-Fi, so without one anyone there can watch on port 8090, no token needed. Then tell `tx`, in
`~/.config/termux-config/config`, and run `tx sensors restart`:

```bash
SENSORS_STREAM_URL="http://user:password@127.0.0.1:8090/video"
```

Write special characters in the password as `%` codes (`@` is `%40`). `tx sensors start` and
`tx motion start --video` warn you while the video is open.

### Camera page

A web page on the phone with the live view, front and back photos, a torch button and the
latest motion photos and clips. `tx sensors url` prints its address:

```
http://<phone>:8765/camera
```

It asks for the token (`tx sensors token`) and forgets it when you close the tab. The live view
needs the IP Webcam app (above); photos, torch and motion work without it. Buttons for anything
not in `SENSORS_ALLOW` are hidden. If you set `SENSORS_ALLOW` yourself, add `motion` to see
motion photos. After updating, run `tx sensors restart`. Use it over Wi-Fi or Tailscale, not a
public tunnel: it's plain HTTP.

## Security

**Lock it down** with one command, on the phone or the Mac, once key login works:

```bash
tx lockdown            # apply and check
tx lockdown --check    # only list what's open
tx lockdown --undo     # apps and sensors back on the Wi-Fi (SSH stays key-only)
```

It turns off SSH passwords and makes your apps and the sensors API listen only on the phone itself. Then it
tries every port on the phone's own network address and lists what still answers, including other Android apps.
Open private pages from the Mac with `tx open camera` or `tx open <app>`; they travel through SSH, encrypted.
To let other devices use one app, run `tx app share <name>`. Public tunnels keep working for private apps.

- **Apps must listen on `$HOST`.** `tx` sets it (and handles `http.server` and Django itself), but an app that hard-codes `0.0.0.0` stays open. The check tells you which.
- **IP Webcam** can't be made private from here: set a login, and stop its server when you don't need it.

- **SSH:** run `tx ssh harden` once key login works. It asks sshd what it will really do, and undoes itself if passwords would still be accepted.
- **Wi-Fi:** your apps, `tx server serve` and the sensors API are plain HTTP, reachable by everyone on the same Wi-Fi. Only the camera page and API ask for a token. On shared Wi-Fi, use Tailscale.
- **Public tunnels** are for apps you want public. `tx tunnel quick` refuses the sensors API and camera ports; don't route a permanent tunnel to them either.
- **Static sites:** deploy the folder without `--cmd`. `python -m http.server` also hands out hidden files such as `.env`.
- **Motion webhook:** anyone who knows an ntfy topic can read it, photos included. Make it long and random.
- **Backups** on the Mac hold private keys and tokens. Snapshots are readable only by you; keep them out of shared folders.
- **Updates:** `tx update` runs whatever is in the GitHub repo, so protect that account with two-factor login.

## Status page

`tx status-page enable` publishes an uptime page for your apps: current state, uptime %
and a bar per day for the last `STATUS_DAYS` (30). It's built from the watchdog's health
checks, rebuilt every round, and runs as the app `status`. It shows only app names and
up/down: no ports, commands or IPs. Make it public with `tx tunnel quick <port>` or a
permanent tunnel (`tx status-page url`). Also served as `status.json`.

## Backups to the Mac

The Mac pulls a snapshot from the phone over SSH (the phone needs no access to the Mac):

```bash
tx backup now              # take a snapshot now
tx backup schedule         # every night at 02:30 (or: tx backup schedule 23:00)
tx backup list             # see snapshots
tx backup status           # schedule, latest snapshot, recent log
tx backup unschedule       # stop the nightly run
```

- **What's saved** (`BACKUP_PATHS`): SSH keys and `authorized_keys`, sshd config and host keys, your tx settings and package lists, Termux settings and boot scripts, tunnel tokens, and shell history. Add your own folders in `~/.config/termux-config/config`, e.g. `BACKUP_PATHS="$BACKUP_PATHS home/projects"`. `.cache`, `node_modules`, `*.tmp` and sockets are skipped (`BACKUP_EXCLUDE`).
- **Where:** `~/Backups/termux/<date_time>/`, with `latest` pointing to the newest. Unchanged files are hard-linked to the previous snapshot, so each night only costs what changed. The newest 14 are kept (`BACKUP_KEEP`).
- **Before each snapshot** the phone's package list is refreshed. If the phone's IP changed, `tx connect` runs automatically. A failed run leaves no half-finished snapshot and shows a macOS notification.
- **Nightly runs** use launchd. If the Mac is asleep at that time, the run happens when it wakes. Log: `~/Library/Logs/termux-config-backup.log`.
- **Snapshots contain private keys and tokens.** They stay on your Mac; don't put `~/Backups/termux` in a shared or public folder.

### Rebuilding a reset phone

1. On the phone: run the one-line installer, then `passwd`.
2. On the Mac: `tx ssh trust u0_xxx@<phone-ip>` (the new phone has a new user name; see `tx ssh info`), then update `Host phone` or run `tx connect phone u0_xxx`.
3. On the Mac: `tx backup restore`. It shows what it will overwrite and asks first, copies the files back, and reinstalls your packages.
4. On the phone: `tx setup all`, restart Termux, then `tx doctor`.

Restore only overwrites the saved paths; other files on the phone are left alone. Pick an older snapshot with `tx backup restore 2026-12-01_023000`.

## VS Code / Antigravity Remote SSH

Remote SSH fails on Termux with `unexpected e_type: 2`, because the editor downloads a glibc Node.js that Android can't run. The integrated terminal also breaks, because Termux shells aren't in `/bin`.

1. Connect from the editor once and let it fail (it leaves its server files on the phone).
2. On the phone: `tx editor patch`
3. Reconnect. Repeat step 2 after each editor update.

## Zsh & Powerlevel10k

`tx setup zsh` (part of `tx setup all`) installs everything the shell needs, and skips what's already there:

- packages: `zsh git curl wget tree`
- [Oh My Zsh](https://ohmyz.sh/) (unattended, keeps your `.zshrc`)
- Powerlevel10k, in Oh My Zsh's custom themes
- the `zsh-autosuggestions` and `zsh-syntax-highlighting` plugins
- gitstatus, downloaded up front so you don't hit `gitstatus failed to initialize` later
- zsh as the default shell

`tx setup dotfiles` then links `.zshrc` and `.p10k.zsh`. Run `p10k configure` to change the prompt.

**If gitstatus still fails** (usually a network or proxy problem): retry with `~/.oh-my-zsh/custom/themes/powerlevel10k/gitstatus/install -f`, or add `POWERLEVEL9K_DISABLE_GITSTATUS=true` to `~/.zshrc` to hide git info in the prompt. Don't load the theme a second time from `~/powerlevel10k`; it already loads through Oh My Zsh.

Aliases: `wlock` / `wulock` take and release the wake lock.

## Tests

Every push and pull request runs [GitHub Actions](.github/workflows/ci.yml):

- **shellcheck** on every script (warnings fail the build)
- **bats tests** in [`tests/`](tests/) on Linux and macOS: settings precedence, locks, free ports, backups, `tx connect`'s config rewrite, the `tx` command, and `tx setup dotfiles` in a throwaway home folder

Run them locally before pushing:

```bash
brew install shellcheck bats-core
shellcheck -S warning -x tx install.sh lib/common.sh tests/helpers.bash scripts/*.sh scripts/*/*.sh
bats tests/
```

Tests never touch your real home folder: each one gets its own temporary `HOME`. Inside tests, end `[[ ... ]]` checks with `|| false`, because macOS's bash 3.2 otherwise ignores a failed check in the middle of a test.

## Limits

Termux has no root and no Docker, and can't use ports below 1024. Use ports like 8080, and a tunnel if you need a public URL.

# g4-music

YouTube Music and video for PowerPC Macs with Mac OS X Tiger, through a Raspberry Pi.

![G4 Video and G4 Music running on an iMac G4 with Mac OS X Tiger](docs/screenshot.png)

![G4 Video browsing a channel and playing a video](docs/screenshot-video.png)

Two native Mac OS X 10.4 Tiger applications — **G4 Music** and **G4 Video** — talk over a direct, isolated Ethernet cable (`10.77.0.1` ↔ `10.77.0.2`) to a Raspberry Pi that handles TLS, YouTube access, audio repackaging, and live video streaming.

*Shared as is. Not affiliated with Apple, Google, or YouTube.*

---

## What you need

- A **PowerPC Mac running Mac OS X 10.4.11 Tiger** (tested on an iMac G4) with **Xcode 2.5** installed
- A **Raspberry Pi 3, 4, or 5** (server and playback tested on Pi 3 and Pi 5; Pi 4 is expected to work; `setup.sh` targets Raspberry Pi OS Lite 64-bit on Debian 13) with a **dedicated SD card** (at least 8 GB, 3 GB free)
- Wi-Fi (or a USB network adapter) on the Pi for internet access, plus an **Ethernet cable** directly between the Pi and the Mac

---

## Important notice about YouTube

- **YouTube's terms of service forbid automated access and downloading without permission.** This project does both.
- **Google may limit or close the account used.** Do not use an account you cannot afford to lose.
- **Personal use only.** Use this only with your own account (or signed out). It unlocks nothing your account does not already have:
  - **Without login (signed out):** YouTube video playback, plus YouTube Music search at 128 kbps.
  - **With login:** Your YouTube Music library playlists, and 256 kbps AAC audio if your account has YouTube Premium.
- **Treat your cookie file like a password.** Never share it or commit it to git.

---

## Set up the Raspberry Pi

1. Flash **Raspberry Pi OS Lite (64-bit)** (Debian 13 / trixie) onto a dedicated SD card using Raspberry Pi Imager. In Imager's settings, configure:
   - Host name, user name, and password
   - Wi-Fi network and country
   - SSH enabled (with your SSH public key if possible)
2. Boot the Pi on Wi-Fi **with the iMac Ethernet cable unplugged**, and connect to it over SSH.
3. Run:

   ```sh
   sudo apt update && sudo apt install -y git && git clone https://github.com/fhoeg/g4-music.git && cd g4-music && ./setup.sh
   ```

`./setup.sh` runs as your normal user and calls `sudo` where needed. It checks the system before changing anything, asks a few questions with detected defaults, configures the isolated `eth0` cable (`10.77.0.1/24`), applies the firewall and optional key-only SSH behind a **3-minute lockout guard** (you confirm from a second SSH terminal before anything is enabled at boot), optionally walks you through YouTube login, prepares the files for the iMac, and runs a live check.

You can stop and re-run `./setup.sh` at any time. Saved non-secret settings live in `/etc/g4music-setup.conf`. Additional commands:

- `./setup.sh login` — install or replace YouTube cookies and optional brand account ID; recommended helper on your computer: `./tools/login <user>@<pi-address>` (manual export fallback in [docs/login.md](docs/login.md))
- `./setup.sh update` — update code and configs after `git pull` (never downgrades `yt-dlp`)
- `./setup.sh network` — update the allowed home interface/subnet after a router change (if the firewall blocks IPv4 SSH on the new subnet, connect using a keyboard and screen at the Pi, or over IPv6 link-local `ssh <user>@<hostname>.local`, then run `./setup.sh network`)
- `./setup.sh check` — run `g4-verify` and live server checks

Because the SD card is dedicated to this appliance, there is no uninstaller: to remove everything, reflash the card.

---

## Set up the iMac

No second Mac is needed: the iMac fetches the source, build script, and MPlayer from the Pi over the Ethernet cable.

1. **Install Xcode 2.5** on the iMac (available free from Apple's developer downloads with an Apple Account, about 900 MB; copy it over by disc or USB drive, or via the Pi's `/var/lib/g4music/drop/` folder after setting up the cable in step 2).
2. **Configure Network:** open *System Preferences → Network*, create a new Location with **Built-in Ethernet** only:
   - Configure IPv4: **Manually**
   - IP Address: `10.77.0.2`
   - Subnet Mask: `255.255.255.0`
   - Router: *(empty)*
   - DNS Servers: *(empty)*
   - IPv6: **Off**
   Plug the Ethernet cable between the iMac and the Pi.
3. **Build both apps** in Terminal on the iMac:

   ```sh
   curl -O http://10.77.0.1:8080/drop/g4build.sh
   sh g4build.sh
   sh g4build.sh video
   ```

`g4build.sh` fetches `app.zip` (and `MPlayer-OSX-Extended_rev8.dmg` for G4 Video) from the Pi if they are not already in `~/Desktop/Drop/`, verifies MPlayer's SHA-1 checksums (both the disk image and the `mplayer` binary inside), compiles with Tiger's `gcc 4.0.1`, installs into `/Applications/`, and launches each app. If a build or checksum check fails, any previously installed app stays untouched.

Optional extras:

- **Disk images:** `sh g4build.sh dmg` and `sh g4build.sh dmg-video` create compressed HFS+ `.dmg` files on the iMac Desktop.
- **File drop helper:** `tools/send [-H host] file...` (from another machine) and `tools/imac/g4drop.sh` (on the iMac) copy files through the Pi's `/drop/` folder.
- **Diagnostic logs:** build output is not uploaded to the Pi unless you pass `--send-log` (or `SEND_LOG=1`). Use `sh g4build.sh log` and `tools/imac-log` if you want to pull app/crash logs from the Pi.
- **No prebuilt apps** are provided in releases: building on the iMac lets you verify the apps directly against the source and avoids redistributing MPlayer binaries.

---

## When it stops working

YouTube changes its web APIs regularly. Try these in order:

1. **Update `yt-dlp` and `ytmusicapi` on the Pi** (first thing to try):

   ```sh
   sudo /opt/g4music/bin/g4-update
   ```

   `g4-update` builds a new virtual environment side by side, checks that it works at least as well as the previous one, and rolls back automatically if it does not. You can also roll back manually at any time:

   ```sh
   sudo /opt/g4music/bin/g4-update --rollback
   ```

2. **Update g4-music itself:**

   ```sh
   cd ~/g4-music && git pull && ./setup.sh update
   ```

   To go back to an older release: `git checkout <tag> && ./setup.sh update`. Updating never replaces a newer `yt-dlp` with an older one.

3. **Refresh expired cookies** (if you use a login): from your regular computer, run `./tools/login <user>@<pi-address>` (or use the manual fallback with `./setup.sh login` on the Pi — see [docs/login.md](docs/login.md)).

---

## Limits

- **Shared as is:** this project is provided without warranty or guarantee of continued compatibility with YouTube.
- **Tested hardware:** server and apps were tested on an iMac G4 with Mac OS X 10.4.11 Tiger, using a Raspberry Pi 3 and a Raspberry Pi 5 (`setup.sh` itself is written for 64-bit Raspberry Pi OS Lite / Debian 13).
- **Music start time:** an uncached song takes about 45 seconds before playback begins (the Pi downloads and repackages the MP4 with Fast Start first). Cached and prefetched tracks start immediately.
- **Video:** streams live at 240p (`133+140`, up to 3 hours); live streams and login-only videos are not supported.
- **Player features:** no shuffle, repeat, playlist editing, or offline library management on the iMac.
- **Testing scope:** automated CI runs offline Python tests, shell checks, firewall syntax checks, and macOS compilation/UI tests, but cannot test real Mac OS X 10.4 Tiger, real QuickTime, or a real Raspberry Pi.

---

## Privacy

- The Pi's nginx access log (`/var/log/nginx/g4music-access.log`) records requests from the iMac — including search queries — and is rotated daily for about 14 days.
- The Mac app logs (`~/Library/Logs/G4Music.log` and `G4Video.log`) never record song titles, playlist names, or search text.
- `sudo /opt/g4music/bin/g4-verify` prints system checks and firewall rules only — never web access logs, searches, titles, account names, or cookies.
- `g4build.sh` does not upload build output to the Pi unless `--send-log` or `SEND_LOG=1` is set.

---

## Documentation and tests

- [docs/login.md](docs/login.md) — exporting YouTube cookies, brand account IDs, and re-login
- [docs/design.md](docs/design.md) — architecture, cable isolation, repackaging, live FLV streaming, and Tiger 10.4 notes
- [docs/api.md](docs/api.md) — HTTP API (XML property lists and JSON) and Safari 2 HTML pages

Offline tests (Python 3.9+):

```sh
python3 -m unittest discover -s tests -v
sh app/tests/run.sh        # on macOS with clang and Cocoa
```

---

## Licenses and credits

- **g4-music** is licensed under the **GNU General Public License v2.0 or later** (`GPL-2.0-or-later`), Copyright (C) 2026 Felix. See [LICENSE](LICENSE).
- **MPlayer** (`dev-SVN-r28284`, PowerPC build from MPlayer OSX Extended rev8) is licensed under the **GPL-2.0** (see [app/video/dist/GPL-2.0.txt](app/video/dist/GPL-2.0.txt) and [app/video/dist/README-MPlayer.txt](app/video/dist/README-MPlayer.txt)). MPlayer is never stored in this repository; `setup.sh` downloads `MPlayer-OSX-Extended_rev8.dmg` from the Google Code archive and verifies its SHA-256 and SHA-1 checksums. Anyone who redistributes a built `G4 Video.app` or `G4 Video` disk image must also provide MPlayer's corresponding source code under the GPL. Parts of `app/video/PictureView.m` and `app/video/MPlayerTask.h` are modelled on or copied from MPlayer's `vo_quartz.c` and `vo_macosx.h` (copyright MPlayer authors, GPL-2.0-or-later).
- Installed on the user's Pi from Debian or PyPI (not redistributed here): [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense), [ytmusicapi](https://github.com/sigma67/ytmusicapi) (MIT), [Deno](https://deno.com/) (MIT), [FFmpeg](https://ffmpeg.org/), and [nginx](https://nginx.org/).
- Not affiliated with Apple, Google, or YouTube.

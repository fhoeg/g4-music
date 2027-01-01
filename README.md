# Sunflower

Music, video and chat for PowerPC Macs with Mac OS X Tiger, through a Raspberry Pi.

![G4 Music, G4 Video and G4 Chat running on an iMac G4 with Mac OS X Tiger](docs/screenshot.png)

![G4 Video playing a video](docs/screenshot-video.png)

*Video still: Big Buck Bunny, © Blender Foundation, CC BY 3.0.*

Three native Mac OS X 10.4 Tiger applications — **G4 Music**, **G4 Video**, and **G4 Chat** — talk over a direct, isolated Ethernet cable (`10.77.0.1` ↔ `10.77.0.2`) to a Raspberry Pi that handles TLS, YouTube access, audio repackaging, live video streaming, and optional AI chat.

*Shared as is. Not affiliated with Apple, Google, or YouTube.*

---

## What you need

- A **PowerPC Mac running Mac OS X 10.4.11 Tiger** (tested on an iMac G4 800 MHz; other G4s should work; G3, G5, and Leopard are untested)
- A **Raspberry Pi 3, 4, or 5** (server and playback tested on Pi 3 and Pi 5; Pi 4 is expected to work; `setup.sh` targets Raspberry Pi OS Lite 64-bit on Debian 13) with a **dedicated SD card** (at least 8 GB, 3 GB free)
- Wi-Fi (or a USB network adapter) on the Pi for internet access, plus an **Ethernet cable** directly between the Pi and the Mac
- **No paid account is required to start:** G4 Video and YouTube Music search (128 kbps) work signed out. Your own playlists need a YouTube login (using **Firefox on a second computer**), and 256 kbps AAC needs YouTube Premium.
- **For G4 Chat (optional):** a personal Google account with access to Antigravity CLI (`agy`; tested with a Google AI subscription), or another AI provider added via [docs/developers.md](docs/developers.md).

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
2. Boot the Pi on Wi-Fi **with the Mac Ethernet cable unplugged**, and connect to it over SSH.
3. Run:

   ```sh
   sudo apt update && sudo apt install -y git && git clone https://github.com/fhoeg/sunflower.git && cd sunflower && ./setup.sh
   ```

`./setup.sh` runs as your normal user and calls `sudo` where needed. It checks the system before changing anything, asks a few questions with detected defaults, configures the isolated `eth0` cable (`10.77.0.1/24`), applies the firewall and optional key-only SSH behind a **3-minute lockout guard** (you confirm from a second SSH terminal before anything is enabled at boot), optionally walks you through YouTube login, downloads the verified Mac disk images (from `release/apps.txt`) and MPlayer into `/var/lib/g4music/drop/`, and runs a live check.

You can stop and re-run `./setup.sh` at any time. Saved non-secret settings live in `/etc/g4music-setup.conf`. Additional commands:

- `./setup.sh login` — install or replace YouTube cookies and optional brand account ID; recommended helper on a second computer with Firefox: `./tools/login <user>@<pi-address>` (manual export fallback in [docs/login.md](docs/login.md))
- `./setup.sh update` — update code, configs, and verified release disk images after `git pull` (never downgrades `yt-dlp`; updates G4 Chat if installed without touching `agy`)
- `./setup.sh chat` — install, repair, or update the optional **G4 Chat** assistant service (runs a live lock test for `agy` before enabling; skips `agy` install/lock test when another backend is configured in `/etc/g4chat.conf`; no firewall change)
- `./setup.sh chat remove` — remove the G4 Chat service and nginx drop-in (asks before deleting chat history or Google login; leaves G4 Music and G4 Video untouched)
- `./setup.sh network` — update the allowed home interface/subnet after a router change (if the firewall blocks IPv4 SSH on the new subnet, connect using a keyboard and screen at the Pi, or over IPv6 link-local `ssh <user>@<hostname>.local`, then run `./setup.sh network`)
- `./setup.sh check` — run `g4-verify` and live server checks

Because the SD card is dedicated to this appliance, there is no uninstaller: to remove everything, reflash the card.

---

## Set up the Mac

No Terminal and no Xcode are needed on the Mac: the Raspberry Pi fetches the ready-made disk images and MPlayer for you.

1. **Configure Network:** open *System Preferences → Network*, create a new Location with **Built-in Ethernet** only:
   - Configure IPv4: **Manually**
   - IP Address: `10.77.0.2`
   - Subnet Mask: `255.255.255.0`
   - Router: *(empty)*
   - DNS Servers: *(empty)*
   - IPv6: **Off**
   Plug the Ethernet cable between the Mac and the Pi.
2. **Install the apps:** open **Safari** on the Mac, go to `http://10.77.0.1:8080/`, click **Get the apps**, open each `.dmg`, and drag **G4 Music**, **G4 Video**, and **G4 Chat** into **Applications**. (You can also copy the `.dmg` files from GitHub Releases on a USB stick.)
3. **Get MPlayer for G4 Video:** open **G4 Video** and click **Get MPlayer**. The app downloads `MPlayer-OSX-Extended_rev8.dmg` from your Pi, checks its SHA-1 checksums, and installs `mplayer.app` into `~/Library/Application Support/G4 Video/`.
4. **Optional — G4 Chat:** run `./setup.sh chat` on the Pi. G4 Chat provides a brushed-metal Minds window with animated glass marbles, custom Minds, and glossy speech bubbles backed by a locked-down `agy` service on the Pi (or another AI backend configured via [docs/developers.md](docs/developers.md)). Personal Google account only: Google's Antigravity terms allow headless mode, a third-party UI, and custom agents, but forbid account sharing and using `agy` as a raw model proxy for an external agent loop (one message yields one answer).

### Building from source on Tiger (optional)

If you prefer to compile the apps yourself on Mac OS X 10.4.11 Tiger, install **Xcode 2.5**, connect the Ethernet cable, and run in Terminal on the Mac:

```sh
curl -O http://10.77.0.1:8080/drop/g4build.sh
sh g4build.sh
sh g4build.sh video
sh g4build.sh chat
```

`g4build.sh` fetches `app.zip` (and `MPlayer-OSX-Extended_rev8.dmg` for local `g4build.sh video` builds) from the Pi if not already in `~/Desktop/Drop/`, verifies MPlayer's SHA-1 checksums, compiles with Tiger's `gcc 4.0.1`, installs into `/Applications/`, and launches each app. If a build or checksum check fails, any previously installed app stays untouched.

Other `g4build.sh` and helper commands:

- **Release disk images:** `sh g4build.sh release` builds all three apps in a temporary folder (without MPlayer and without touching `/Applications/`) and writes `G4-Music-1.2.0.dmg`, `G4-Video-1.1.0.dmg`, `G4-Chat-1.1.0.dmg`, and `SHA1SUMS.txt` to `~/Desktop/Sunflower/`.
- **Local personal disk images:** `sh g4build.sh dmg` and `sh g4build.sh dmg-video` pack your locally installed apps onto the Desktop (`dmg-video` bundles MPlayer for personal use only).
- **File drop helper:** `tools/send [-H host] file...` (from another machine) and `tools/imac/g4drop.sh` (on the Mac) copy files through the Pi's `/drop/` folder.
- **Diagnostic logs:** build output is not uploaded to the Pi unless you pass `--send-log` (or `SEND_LOG=1`). Use `sh g4build.sh log` and `tools/imac-log` if you want to pull app/crash logs from the Pi.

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

2. **Update Sunflower itself:**

   ```sh
   cd ~/sunflower && git pull && ./setup.sh update
   ```

   To go back to an older release: `git checkout <tag> && ./setup.sh update`. Updating never replaces a newer `yt-dlp` with an older one.

3. **Refresh expired cookies** (if you use a login): from your regular computer with Firefox, run `./tools/login <user>@<pi-address>` (or use the manual fallback with `./setup.sh login` on the Pi — see [docs/login.md](docs/login.md)).

---

## Limits

- **Shared as is:** this project is provided without warranty or guarantee of continued compatibility with YouTube.
- **Tested hardware:** server and apps were tested on one iMac G4 800 MHz with Mac OS X 10.4.11 Tiger, using a Raspberry Pi 3 and a Raspberry Pi 5 (`setup.sh` itself is written for 64-bit Raspberry Pi OS Lite / Debian 13). Other G4s and Pi 4 should work; G3, G5, and Leopard are untested.
- **Music start time:** an uncached song takes about 45 seconds before playback begins (the Pi downloads and repackages the MP4 with Fast Start first). Cached and prefetched tracks start immediately.
- **Video:** streams live at 240p (`133+140`, up to 3 hours); live streams and login-only videos are not supported.
- **Player features:** no shuffle, repeat, offline audio library management on the Mac, or editing/deleting of existing YouTube Music playlists. G4 Music supports searching **Songs**, **Albums**, and **Artists** (with Top Songs and Albums), creating and extending local playlists on the Mac from **G4 Chat** (with rename, delete, and song removal), and optionally saving a local playlist as a new **private** playlist on your signed-in YouTube Music account after explicit confirmation (can be disabled on the Pi with `playlist_save = no` in `/etc/g4music.conf`).
- **Testing scope:** automated CI runs offline Python tests, shell checks, firewall syntax checks, and macOS compilation/UI tests, but cannot test real Mac OS X 10.4 Tiger, real QuickTime, or a real Raspberry Pi.

---

## Privacy

- The Pi's nginx access log (`/var/log/nginx/g4music-access.log`) records requests from the Mac — including search queries — and is rotated daily for about 14 days. Chat messages, playlist song-matching lookups (`POST /api/match`), and playlist saves (`POST /api/library/create`) are sent only in `POST` request bodies, so chat text, looked-up song names, saved playlist titles, and account names never appear in nginx access logs, service logs, or Mac app logs.
- Chat messages are sent to Google through your own Antigravity CLI (`agy`) account (or your configured AI backend). When chatting with a Mind that has music and video control enabled (built-in G4 and DJ, or custom Minds with *"May control music and video"* turned on), the current G4 Music song title, artist, play state, volume, and local playlist names are sent with the message so it can answer *"what's playing?"* or add songs to an existing local playlist. Chat history and custom Mind definitions are stored on the Pi under `/var/lib/g4chat` (mode `0700`, readable only by `g4chat` and root) and can be cleared per Mind via **Mind → Start Over**, deleted per custom Mind via **Mind → Delete Mind...**, or removed with `./setup.sh chat remove`.
- The Mac app logs (`~/Library/Logs/G4Music.log`, `G4Video.log`, and `G4Chat.log`) never record song titles, playlist names, search text, or chat text.
- `sudo /opt/g4music/bin/g4-verify` prints system checks and firewall rules only — never web access logs, searches, titles, account names, or cookies.
- `g4build.sh` does not upload build output to the Pi unless `--send-log` or `SEND_LOG=1` is set.

---

## Documentation and tests

- [docs/login.md](docs/login.md) — exporting YouTube cookies, brand account IDs, and re-login
- [docs/design.md](docs/design.md) — architecture, cable isolation, repackaging, live FLV streaming, and Tiger 10.4 notes
- [docs/api.md](docs/api.md) — HTTP API (XML property lists and JSON) and Safari 2 HTML pages
- [docs/developers.md](docs/developers.md) — adding another AI provider or another music source, and running the offline dev server

Offline tests (Python 3.9+):

```sh
python3 -m unittest discover -s tests -v
sh app/tests/run.sh        # on macOS with clang and Cocoa
```

---

## Licenses and credits

- **Sunflower** (`G4 Music`, `G4 Video`, `G4 Chat`, and the Raspberry Pi services) is licensed under the **GNU General Public License v2.0 or later** (`GPL-2.0-or-later`), Copyright (C) 2026 Felix. See [LICENSE](LICENSE).
- **MPlayer** (`dev-SVN-r28284`, PowerPC build from MPlayer OSX Extended rev8) is licensed under the **GPL-2.0** (see [app/video/dist/GPL-2.0.txt](app/video/dist/GPL-2.0.txt) and [app/video/dist/README-MPlayer.txt](app/video/dist/README-MPlayer.txt)). MPlayer is never stored in this repository or included in release disk images; each user's Pi downloads `MPlayer-OSX-Extended_rev8.dmg` from the Google Code archive with SHA-256/SHA-1 verification, and G4 Video fetches it from the Pi on first start. Parts of `app/video/PictureView.m` and `app/video/MPlayerTask.h` are modelled on or copied from MPlayer's `vo_quartz.c` and `vo_macosx.h` (copyright MPlayer authors, GPL-2.0-or-later).
- Installed on the user's Pi from Debian or PyPI (not redistributed here): [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense), [ytmusicapi](https://github.com/sigma67/ytmusicapi) (MIT), [Deno](https://deno.com/) (MIT), [FFmpeg](https://ffmpeg.org/), and [nginx](https://nginx.org/).
- Not affiliated with Apple, Google, or YouTube.

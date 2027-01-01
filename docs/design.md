# Design Notes

This page summarizes the key architectural decisions behind **Sunflower** (G4 Music, G4 Video, G4 Chat, and the Raspberry Pi services) and the Mac OS X 10.4 Tiger quirks the code works around. See [docs/developers.md](developers.md) if you want to plug in another AI provider or music source.

---

## 1. Why the Raspberry Pi sits in the middle

A PowerPC Mac running Mac OS X 10.4.11 Tiger (2007) cannot speak modern TLS, cannot run JavaScript runtimes required by YouTube extractors, and cannot decode modern streaming containers directly. Placing a Raspberry Pi on a dedicated Ethernet cable keeps the Mac completely offline while letting the Pi handle:

- All HTTPS / TLS and YouTube authentication (`yt-dlp` + Deno + `ytmusicapi`)
- Audio downloading, repackaging, cover art fetching, and LRU disk caching
- Live video stream muxing into FLV without writing video files to the SD card
- Serving a simple HTTP/1.1 XML property list API and static files over `http://10.77.0.1:8080`

---

## 2. Why audio files are repackaged (`faststart`)

YouTube Music delivers audio as fragmented DASH MP4 (`itag 141` 256 kbps AAC-LC with Premium, or `itag 140` 128 kbps AAC-LC). QuickTime 7 on Tiger cannot play fragmented MP4 (`moof` boxes) and stalls or fails when the `moov` index sits at the end of the file.

`g4-fetch` downloads one track at a time (serialized under a file lock to keep Pi 3 RAM bounded around ~340 MB peak with Deno), verifies AAC-LC stereo with `ffprobe`, remuxes with `ffmpeg -c copy -movflags +faststart` (no re-encoding), checks box order (`moov` before `mdat`, no `moof`) in `pi/lib/mp4check.py`, and publishes the `.m4a` atomically last so clients never observe a half-written track. Because `faststart` requires the whole file first, an uncached song takes ~45 seconds before playback begins; `fetchqueue.py` prefetches the next 2 tracks in the background.

---

## 3. Why 240p live FLV and MPlayer for video

QuickTime 7 on a G4 struggles with modern H.264 MP4 streams and progressive seeking. **G4 Video** instead runs PowerPC MPlayer (`dev-SVN-r28284` from MPlayer OSX Extended rev8) in `-slave` mode with shared-memory video (`MPlayerOSXVOProto`) drawn via QuickTime (`NSQuickDrawView`). Release disk images do not bundle MPlayer: on first launch (or on Play), G4 Video fetches `MPlayer-OSX-Extended_rev8.dmg` from the Raspberry Pi via `Resources/get-mplayer.sh`, checks SHA-1 of both the disk image and binary, and installs `mplayer.app` into `~/Library/Application Support/G4 Video/`. Local personal builds with `g4build.sh video` can still bundle MPlayer inside the app, and G4 Video checks `MPlayerPath`, inside the app bundle, and Application Support in that order:

- **Why 240p (`133+140`):** Smooth real-time playback on a PowerPC G4 without saturating the CPU, and low bandwidth.
- **Why live FLV (`POST /api/stream` + `GET /stream/<token>.flv`):** Writing gigabytes of video to an SD card wears it out and delays playback. Instead, `pi/lib/videostream.py` fetches only the MP4 initialization header and `sidx` index (bounded range requests, `<= 2 MB`, HTTPS `*.googlevideo.com` only), computes the exact keyframe start time `K` for seeking, feeds bounded video and audio byte ranges through two OS pipes into `ffmpeg`, and streams unbuffered FLV straight to MPlayer. Video searches, channel lists, thumbnails, and streaming never use cookies.

---

## 4. How the Ethernet cable is isolated

The iMac never reaches the Internet or the home network:

- **Static link:** `eth0` on the Pi is `10.77.0.1/24` with no gateway, no DNS, `ipv4.never-default yes`, and IPv6 disabled (`sysctl` + NetworkManager). The iMac is `10.77.0.2/24` with empty router and DNS.
- **No routing:** `net.ipv4.ip_forward = 0`, `net.ipv6.conf.all.forwarding = 0`, `nftables` `forward` chain policy `drop`, and no NAT rules anywhere.
- **Strict firewall (`pi/etc/nftables/g4.conf`):** From `eth0`, only TCP port `8080` to `10.77.0.1` and ICMP echo requests are accepted; everything else (including SSH and any IPv6) is dropped. From the home interface, only SSH from the detected home subnet (and link-local IPv6), mDNS/DHCPv6, and ICMP are accepted; routable IPv6 SSH is rejected with TCP RST so SSH falls back to IPv4 immediately.
- **Process isolation:** `g4-server` binds only to `127.0.0.1:8081` as the unprivileged `g4music` user under systemd hardening (`ProtectSystem=strict`, `ProtectHome=yes`, `NoNewPrivileges=yes`). `nginx` listens only on `10.77.0.1:8080` (with `ip_nonlocal_bind = 1` so it starts even when the cable is unplugged). `avahi-daemon` denies `eth0`.

---

## 5. Mac OS X 10.4 Tiger pitfalls

- **Objective-C 1.0 only (`gcc 4.0.1`):** No `@property`, `@synthesize`, `@autoreleasepool`, fast enumeration (`for (x in y)`), blocks, or modern literals (`@[]`, `@{}`). `app/tests/check_tiger.py` enforces this statically along with a Tiger 10.4 symbol allowlist (`app/tests/tiger-words.txt`).
- **Classic `.icns` format:** Tiger's IconServices cannot read PNG-in-icns chunks produced by modern `iconutil`. `tools/make-icns` writes classic PackBits RLE `is32`/`il32`/`ih32`/`it32` chunks with 8-bit `s8mk`/`l8mk`/`h8mk`/`t8mk` masks.
- **Code-built menus without a nib:** `buildMenus` must run in `applicationWillFinishLaunching:` (not `DidFinishLaunching:`) and call `[NSApp setAppleMenu:]`, leaving both the application menu item and submenu titles empty so Tiger does not render a duplicate blank menu slot.
- **QuickTime AltiVec page-boundary over-read:** On G4 PowerPC, QuickTime's AltiVec YUY2 blitter reads slightly past the last pixel. When a frame size lands near a 4096-byte page boundary (e.g. `256×144×2 = 73728 = 18 × 4096`), reading directly from shared memory segfaults. `app/video/PictureView.m` detects tight page slack (`< 64` bytes) and blits from a page-padded copy.
- **Avoid `[NSUserDefaults synchronize]` during drags:** Calling `synchronize` on every slider event stalls Tiger's UI thread; volume changes are written without forcing a synchronous flush.
- **Pure ASCII Tiger sources and `/bin/sh` portability:** Tiger's `gcc 4.0.1` expects ASCII sources (UTF-8 UI glyphs use explicit `\x..` escapes), and Tiger's `/bin/sh` is bash 2.05b with OpenSSL 0.9.7 (no `openssl base64 -A`), which `tools/imac/g4build.sh` avoids.

---

## 6. Optional G4 Chat service (`g4-chat`) and four-layer isolation

When enabled with `./setup.sh chat`, **G4 Chat** runs as an independent Python standard-library service (`pi/bin/g4-chat`, bound to `127.0.0.1:8082`) behind an optional nginx drop-in (`/etc/nginx/g4music.d/chat.conf`) on the same cable port `8080` (no firewall changes). The backend is selected by `backend = agy` in `/etc/g4chat.conf` (with `pi/lib/chat_echo.py` as a tiny reference backend and `/etc/g4chat.env` read by systemd for optional API keys). By default it drives the unmodified Antigravity CLI (`agy`) in persistent `--input-format stream-json --output-format stream-json` mode (at most 2 processes, closed after 10 idle minutes and resumed via `--conversation`; new conversation after 6 idle hours).

Four independent layers lock `agy` down:

1. **Custom agents (`pi/etc/chat/agents/*.md` for the three built-in Minds, plus server-generated `/var/lib/g4chat/workspace/.agents/agents/<id>.md` for user-created Minds):** `excludeDefaultComponents: true` with only `search_web` or `tools: []`. User instructions are written only into the Markdown body with frontmatter delimiters neutralized, and `g4-verify` audits every generated frontmatter block.
2. **Root-owned deny rules (`pi/etc/chat/settings.json`):** `agentMode: ""` and explicit denies for `command(*)`, `read_file(*)`, `write_file(*)`, `read_url(*)`, `execute_url(*)`, `download_url(*)`, and `mcp(*)`, plus mandatory `--disable-slash-commands` so `/...` messages stay plain text.
3. **Runtime tool-event watcher (`pi/lib/chat_agy.py`):** every non-`init` stream event is inspected; any tool invocation other than allowed `search_web` kills the process immediately and ends the turn.
4. **OS & systemd confinement (`pi/etc/systemd/g4-chat.service`):** dedicated nologin user `g4chat` (locked password, no sudo), `NoNewPrivileges=yes`, `ProtectSystem=strict`, `PrivateTmp=yes`, `ProtectHome=tmpfs` exposing only `/home/g4chat`, and `InaccessiblePaths=/var/lib/g4music` so YouTube cookies do not exist for the chat process.

`./setup.sh chat` runs a live lock test before enabling `g4-chat.service` and leaves the service off if the test fails. `./setup.sh chat remove` removes the service and nginx drop-in while leaving G4 Music and G4 Video intact.

On Tiger, **G4 Chat.app** (`app/chat/`) reuses `app/Api.m` with a single long-poll `GET /api/chat/wait?since=N` active only while an answer is pending, self-drawn glossy speech bubbles using `CGShading` and manual rounded `NSBezierPath` arcs (since `NSGradient` and `bezierPathWithRoundedRect:` are 10.5+), lazily loaded 24-frame marble sprite strips (`app/chat/marbles/*.png`, rendered with `tools/marbles/ominous/marble_ominous.py`) shown in the Minds window, beside Mind bubbles (still), and in the thinking state (animated) and driven by one shared low-rate timer that redraws only dirty marble rectangles and stops when no animated marble is visible or the app is hidden/inactive, Dock badges drawn via `[NSApp setApplicationIconImage:]` (since `NSDockTile` is 10.5+), and runtime loading of Apple's iChat sounds from the user's own `/Applications/iChat.app` with fallback to `/System/Library/Sounds`.

For Minds with music and video control enabled (`actions: true`: built-in G4 and DJ, or user Minds with *"May control music and video"* enabled), G4 Chat attaches the current G4 Music playback state (`state`, `title`, `artist`, `volume`, plus bounded local `playlists`, `selected_playlist`, and `last_playlist`) to `POST /api/chat/send` and receives at most one validated action (`music_play`, `music_search`, `music_pause`, `music_resume`, `music_next`, `music_volume`, `music_playlist`, `music_playlist_add`, `video_search`). Every action is validated three times — on the Pi (`pi/lib/chat_actions.py`), in G4 Chat (`app/chat/ChatActions.m`), and in G4 Music / G4 Video (`app/G4IPC.h`) — and delivered over `NSDistributedNotificationCenter` with `NSNotificationSuspensionBehaviorDeliverImmediately` (launching the target app and waiting for its ready notification if closed). Raw `ACTION` lines (including multi-line or incomplete ones) are stripped during streaming and at completion so they never appear in chat bubbles or history.

---

## 7. Artist browsing, chat playlists, and opt-in saving to YouTube Music

- **Artists search (`GET /api/search?kind=artists`, `GET /api/artist?id=UC...`):** G4 Music's third search segment searches artists using the signed-out YouTube Music client. Opening an artist fetches top songs and albums (up to 3 requests, cached for 10 minutes; partial fallbacks are not cached for 10 minutes; singles without a playlist ID are omitted) and shows a 26 px navigation bar with **Back** and **Top Songs | Albums**. The Safari 2 `/search` page keeps its own allowed-kinds list (`songs`, `videos`, `albums`) so `artists` is rejected there.
- **Playlists from chat (`POST /api/match`, `pi/lib/songmatch.py`, `app/PlaylistBuilder.*`, `app/LocalPlaylists.*`):** When a Mind proposes a `music_playlist` action (up to 40 `{artist, title}` entries and target length 10–120 minutes) or a `music_playlist_add` action (optional target `title`, optional extra `minutes` 5–120, and 1–40 `{artist, title}` entries), G4 Music verifies one song at a time via `POST /api/match` (signed-out `limit=5` search, 0.5 s spacing, 150 uncached lookups/hour separate from playback, 1-hour cache, strict title/artist/duration/non-live matching) while playback and browsing continue. Verified lists are saved locally on the iMac in `~/Library/Application Support/G4 Music/Playlists.plist` (atomic writes; damaged files moved aside; max 50 playlists × 100 songs; `local-<8 hex>` IDs are never sent to the Pi) under the **"On this iMac"** sidebar heading. `music_playlist_add` appends matched non-duplicate songs to an existing local playlist (defaulting when unnamed to the last one built or changed by chat, else the selected local one; missing or ambiguous targets emit a grey note and never create a new playlist). If the local playlist was already saved to YouTube Music, YouTube is not updated and **Save Again...** offers a new private copy.
- **Single opt-in writing call (`POST /api/library/create`, `pi/lib/librarysave.py`):** Saving a local playlist to YouTube Music is the **only** write call in the system (no edit, delete, like, or public visibility). There is no AI action for saving; only clicking **Save to YouTube Music...** and confirming the modal dialog naming the target account triggers the request. The Pi enforces `privacy_status="PRIVATE"` (rejecting unknown fields like `privacy`), requires `X-G4-Client`, verifies the live account name and configured `brand_account` (`onBehalfOfUser`) right before writing, persists a client `request_id` on disk before calling YouTube so retries or restarts never create duplicates, limits writes to 5/hour and 10/day on disk, supports `playlist_save = no` in `/etc/g4music.conf`, and never logs playlist titles, song names, or account names.

# Design Notes

This page summarizes the key architectural decisions behind **g4-music** and the Mac OS X 10.4 Tiger quirks the code works around.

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

QuickTime 7 on a G4 struggles with modern H.264 MP4 streams and progressive seeking. **G4 Video** instead bundles PowerPC MPlayer (`dev-SVN-r28284` from MPlayer OSX Extended rev8) at build time on the Mac and drives it in `-slave` mode with shared-memory video (`MPlayerOSXVOProto`) drawn via QuickTime (`NSQuickDrawView`):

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

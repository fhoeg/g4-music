# g4-music HTTP API (version 1)

This document specifies the HTTP interface served by `g4-server` behind nginx
at `http://10.77.0.1:8080`. Both native Mac OS X 10.4 Tiger apps (**G4 Music**
and **G4 Video**) build on this interface.

## General rules

- **Default format:** Apple XML property list (`Content-Type: application/xml; charset=utf-8`),
  compatible with Tiger's `NSPropertyListSerialization` and `plutil -lint`.
- **JSON for testing:** append `format=json` to any `/api/*` query string
  (`Content-Type: application/json; charset=utf-8`).  The structure is identical.
- **No `None` / null values:** unknown optional fields are omitted (XML plists
  cannot represent `None`).  All text is cleaned of control characters and
  invalid Unicode before serialization.
- **`ok` boolean:** every `/api/*` response contains `ok` (`true` or `false`).
- **Limits:** request bodies are capped at 4096 bytes (`413` above); wrong HTTP
  methods return `405` with an `Allow` header.
- **Input rules:**
  - Video `id`: exactly 11 characters matching `[A-Za-z0-9_-]{11}`.
  - Channel `id`: exactly 24 characters matching `UC[A-Za-z0-9_-]{22}`.
  - Playlist `id`: 2 to 64 characters matching `[A-Za-z0-9_-]{2,64}`.
  - Search `q`: 1 to 200 UTF-8 characters without control characters.
  - `next`: comma-separated list of up to 10 valid video IDs.
  - `ids` (thumbnails): comma-separated list of 1 to 30 valid video or channel IDs.
- **URLs:** `url`, `m3u_url`, and `cover_url` are root-relative paths on the
  same server (e.g. `/media/aqz-KE-bpKQ.m4a` or `/stream/<token>.flv`).
  Static music media under `/media/` is served directly by nginx with
  range-request support; live video streams under `/stream/` are proxied
  unbuffered from `g4-server`.

---

## Endpoints

### 1. `GET /api/status`

Reports server status, login state (`ok`, `signed_out`, `login_required`, or
`unknown`), account name (if known), active fetch (if running), pause time
(if paused), cache usage, and installed package versions.  Does not contact
YouTube.

**Example request:**

```
GET /api/status
```

**Example response (XML plist, HTTP 200):**

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>account_name</key>
	<string>Demo User</string>
	<key>api_version</key>
	<integer>1</integer>
	<key>cache_bytes</key>
	<integer>31457280</integer>
	<key>cache_limit_bytes</key>
	<integer>1048576000</integer>
	<key>cached_tracks</key>
	<integer>3</integer>
	<key>current_fetch</key>
	<dict>
		<key>elapsed</key>
		<integer>14</integer>
		<key>id</key>
		<string>aqz-KE-bpKQ</string>
	</dict>
	<key>login</key>
	<string>ok</string>
	<key>ok</key>
	<true/>
	<key>versions</key>
	<dict>
		<key>yt_dlp</key>
		<string>2026.12.12</string>
		<key>ytmusicapi</key>
		<string>1.12.5</string>
	</dict>
</dict>
</plist>
```

Optional keys omitted when absent: `account_name`, `current_fetch`, `paused_until`.

---

### 2. `GET /api/playlists`

Returns the signed-in account's library playlists, with "Liked Music" (`LM`)
first.  Cached in memory for 10 minutes; pass `refresh=1` to reload.

**Example request:**

```
GET /api/playlists?refresh=1&format=json
```

**Example response (JSON, HTTP 200):**

```json
{
  "ok": true,
  "playlists": [
    {
      "count": 42,
      "id": "LM",
      "title": "Liked Music"
    },
    {
      "count": 12,
      "id": "PLexample123456",
      "title": "Demo Playlist"
    }
  ]
}
```

`count` is omitted if YouTube Music did not report one.  If the login is dead,
this endpoint returns HTTP `401` with `login_required` (never an empty list).

When `signed_out = yes` is configured in `/etc/g4music.conf`, this endpoint
returns HTTP `200` with an empty list and a friendly notice instead of an error:

```json
{
  "message": "Playlists need a login. Use Search to play songs, or run ./setup.sh login on the Pi.",
  "ok": true,
  "playlists": [],
  "signed_out": true
}
```

---

### 3. `GET /api/playlist?id=<playlist_id>`

Returns playlist title and up to 2000 tracks.  Also works for album
`playlistId` values returned by album search.  Cached in memory for 10 minutes;
pass `refresh=1` to reload.  Each track's `cached` boolean is always refreshed
against disk.

**Example request:**

```
GET /api/playlist?id=LM&format=json
```

**Example response (JSON, HTTP 200):**

```json
{
  "id": "LM",
  "ok": true,
  "title": "Liked Music",
  "tracks": [
    {
      "album": "Open Movie Soundtrack",
      "artist": "Blender Foundation",
      "cached": true,
      "duration": 635,
      "id": "aqz-KE-bpKQ",
      "playable": true,
      "title": "Big Buck Bunny"
    }
  ]
}
```

Track fields (fixed allowlist): `id`, `title`, `artist`, `album`, `duration`
(integer seconds), `playable` (boolean), `cached` (boolean).  Unknown optional
fields (`artist`, `album`, `duration`) are omitted.

---

### 4. `GET /api/search?q=<query>&kind=<songs|videos|albums|youtube|channels>[&page=<N>]`

Searches YouTube Music (`songs`, `videos`, `albums`; default `songs`), or
YouTube without cookies (`youtube` for videos, `channels` for channels).

**Example request (YouTube video search, `kind=youtube`):**

```
GET /api/search?q=Big+Buck+Bunny&kind=youtube&page=1&format=json
```

**Example response (`kind=youtube`, HTTP 200):**

```json
{
  "kind": "youtube",
  "more": true,
  "ok": true,
  "page": 1,
  "query": "Big Buck Bunny",
  "videos": [
    {
      "age": "5 days ago",
      "channel": "Blender Foundation",
      "channel_id": "UCSMOQeBJ2RAnuFungnQOxLg",
      "duration": 635,
      "id": "aqz-KE-bpKQ",
      "playable": true,
      "title": "Big Buck Bunny",
      "views": 1234567
    }
  ]
}
```

**Example request (YouTube channel search, `kind=channels`):**

```
GET /api/search?q=Blender&kind=channels&page=1&format=json
```

**Example response (`kind=channels`, HTTP 200):**

```json
{
  "channels": [
    {
      "id": "UCSMOQeBJ2RAnuFungnQOxLg",
      "subscribers": 612000,
      "title": "Blender Foundation"
    }
  ],
  "kind": "channels",
  "more": true,
  "ok": true,
  "page": 1,
  "query": "Blender"
}
```

Runs `yt-dlp` as a separate process without cookies, one list request at a time,
30-second limit, cached in memory for 10 minutes, up to 60 YouTube list requests
per hour (hitting this hourly cap returns `paused` and does **not** pause G4
Music).  Up to 5 pages of 20 raw entries per search (`page=1..5`).  Repeats are
dropped against unexpired cached earlier pages; `more` depends on the raw entry
count before filtering and the page cap.  Live streams and entries without a
positive length are omitted; videos longer than 3 hours are included with
`playable: false`.  Optional fields (`channel`, `channel_id`, `views`, `age`,
`subscribers`) are omitted when unavailable.

---

### 4b. `GET /api/channel?id=<channel_id>[&page=<N>]`

Lists a YouTube channel's videos newest first without cookies (`GET` only).

- `id` (required): valid channel ID matching `UC[A-Za-z0-9_-]{22}`.
- `page` (optional, default `1`): integer `1..10`, 30 raw entries per page.
- Shares the same serialization, 10-minute cache, and 60/hour limit as YouTube
  search.  When yt-dlp omits per-entry channel metadata, the server fills in
  `channel` and `channel_id` from the channel itself.  A channel without a
  videos tab returns `404` `not_available` with `"This channel has no videos."`.

**Example response (JSON, HTTP 200):**

```json
{
  "id": "UCSMOQeBJ2RAnuFungnQOxLg",
  "more": true,
  "ok": true,
  "page": 1,
  "title": "Blender Foundation",
  "videos": [
    {
      "age": "5 days ago",
      "channel": "Blender Foundation",
      "channel_id": "UCSMOQeBJ2RAnuFungnQOxLg",
      "duration": 635,
      "id": "aqz-KE-bpKQ",
      "playable": true,
      "title": "Big Buck Bunny",
      "views": 1234567
    }
  ]
}
```

---

### 4c. `GET /api/thumbs?ids=<id1,id2,...>`

Fetches JPEG thumbnails for up to 30 video or channel IDs (`GET` only).

- Video IDs use the fixed URL `https://i.ytimg.com/vi/<ID>/default.jpg`.
- Channel IDs use only the avatar URL remembered in memory from a channel
  search on `yt3.googleusercontent.com` or `yt3.ggpht.com`.
- HTTPS only, no redirects, 5-second timeout, maximum 64 KB, JPEG header check,
  at most 6 concurrent fetches, last 300 pictures kept in memory.
- Missing or failing pictures are omitted, never an error.  Returns an empty
  `thumbs` dictionary without network traffic while YouTube rate-limit pause is
  active.
- In XML plist responses, each value in `thumbs` is `<data>` (raw JPEG bytes).
  With `format=json`, each value is a base64-encoded ASCII string.

**Example response (JSON, HTTP 200):**

```json
{
  "ok": true,
  "thumbs": {
    "aqz-KE-bpKQ": "/9j/4AAQ..."
  }
}
```

**Example request (songs or videos):**

```
GET /api/search?q=Big+Buck+Bunny&kind=songs&format=json
```

**Example response (songs/videos, HTTP 200):**

```json
{
  "kind": "songs",
  "ok": true,
  "query": "Big Buck Bunny",
  "tracks": [
    {
      "album": "Open Movie Soundtrack",
      "artist": "Blender Foundation",
      "cached": false,
      "duration": 635,
      "id": "aqz-KE-bpKQ",
      "playable": true,
      "title": "Big Buck Bunny"
    }
  ]
}
```

**Example request (albums):**

```
GET /api/search?q=Test+Tapes&kind=albums&format=json
```

**Example response (albums, HTTP 200):**

```json
{
  "albums": [
    {
      "artist": "Synth Ensemble",
      "id": "OLAK5uy_example123",
      "title": "Test Tapes",
      "year": "2023"
    }
  ],
  "kind": "albums",
  "ok": true,
  "query": "Test Tapes"
}
```

Each album's `id` is a `playlistId` that can be passed directly to
`GET /api/playlist?id=...`.

---

### 5. `POST /api/prepare`

Replaces the music fetch wishes with `id` plus the first `prefetch` (default 2)
entries from `next`.  If a fetch is running for a song no longer in the wish
list (or a prefetch blocking an uncached primary song), it is stopped.  New
fetches start after a 1.5-second debounce delay.  Returns the current state of
all named IDs.  A repeated `prepare` for the same failed primary song does not
retry within 1 hour unless `retry=1` is passed.  Music only (`kind` is not
accepted and returns HTTP `400` `bad_request`).

**Example request:**

```
POST /api/prepare?format=json
Content-Type: application/x-www-form-urlencoded

id=aqz-KE-bpKQ&next=DEMOtrack02,DEMOtrack03
```

**Example response (JSON, HTTP 200):**

```json
{
  "ok": true,
  "tracks": [
    {
      "elapsed": 12,
      "id": "aqz-KE-bpKQ",
      "state": "loading"
    },
    {
      "id": "DEMOtrack02",
      "queued": true,
      "state": "waiting"
    },
    {
      "id": "DEMOtrack03",
      "queued": true,
      "state": "waiting"
    }
  ]
}
```

---

### 6. `GET /api/track?id=<video_id>`

Returns the current state of one music track: `waiting`, `loading`, `ready`,
or `error`.  When `state` is `waiting`, the boolean `queued` indicates whether
the item is in the server's active fetch wishes (`true`) or has not been
prepared yet (`false`).  Music only (`kind` is not accepted and returns HTTP
`400` `bad_request`).

**Example request:**

```
GET /api/track?id=aqz-KE-bpKQ&format=json
```

**Example response (`waiting`, HTTP 200):**

```json
{
  "id": "aqz-KE-bpKQ",
  "ok": true,
  "queued": true,
  "state": "waiting"
}
```

**Example response (`loading`, HTTP 200):**

```json
{
  "elapsed": 18,
  "id": "aqz-KE-bpKQ",
  "ok": true,
  "state": "loading"
}
```

**Example response (`ready`, HTTP 200):**

```json
{
  "album": "Open Movie Soundtrack",
  "artist": "Blender Foundation",
  "cover_url": "/media/aqz-KE-bpKQ.jpg",
  "duration": 635,
  "id": "aqz-KE-bpKQ",
  "itag": "141",
  "kbps": 256,
  "m3u_url": "/media/aqz-KE-bpKQ.m3u",
  "ok": true,
  "size": 10176441,
  "state": "ready",
  "title": "Big Buck Bunny",
  "url": "/media/aqz-KE-bpKQ.m4a"
}
```

Optional fields omitted when unavailable: `title`, `artist`, `album`,
`duration`, `itag`, `kbps`, `cover_url`, `m3u_url`.  When present, `cover_url`
serves a cached JPEG thumbnail fetched from YouTube (`maxresdefault.jpg`,
1280×720, falling back to `mqdefault.jpg`, 320×180).

**Example response (`error`, HTTP status matches error code):**

```json
{
  "error": {
    "code": "not_available",
    "message": "This item is not available (removed, private, or blocked in this country)."
  },
  "id": "ERRnotavail",
  "ok": false,
  "state": "error"
}
```

---

### 7. `POST /api/stream`

Prepares one YouTube video for live FLV streaming without cookies and without
storing video files on disk.  Any previous preparation or active stream is
ended immediately.

**Parameters (form body or query string):**

- `id` (required): valid 11-character YouTube video ID.
- `start` (optional, default `0`): requested start time in seconds (`0` to
  `10800`).
- `quality` (optional, default `240`): `240` (`133+140`, fallback `160+140`)
  or `360` (`134+140`, fallback `133+140`, `160+140`).

**Example request:**

```
POST /api/stream?format=json
Content-Type: application/x-www-form-urlencoded

id=aqz-KE-bpKQ&start=120&quality=240
```

**Example response (JSON, HTTP 200):**

```json
{
  "duration": 635,
  "height": 240,
  "itag": "133+140",
  "ok": true,
  "start": 116.783,
  "title": "Big Buck Bunny",
  "url": "/stream/82fac4c32557e36482d89a1e8e50a4a2.flv",
  "width": 426
}
```

- `start` is the real keyframe start time `K` (from the video's `sidx` index,
  at or before the requested `start`).
- Extracted video metadata and `sidx` indices are cached in memory for 5 hours
  (last 5 videos), so jumping reuses the addresses without re-running `yt-dlp`
  and does not count against the rate limits (20 newly prepared videos/hour,
  100/day; persisted across restarts).
- Tries `visionos` first without cookies; probes the first 256 KB and the last
  byte of picture and sound in parallel; on HTTP 403 falls back once to the
  default `yt-dlp` clients while holding `work/fetch.lock` (wait at most 60 s).
- Only requests `https://*.googlevideo.com` hosts (also after redirects) with
  bounded `Range` headers of at most 2 MB.  No YouTube URL ever appears in any
  response, log, error text, or process argument.

Video-specific `not_available` messages:
- Needs login / age-restricted / members-only:
  `"This video needs a login, which the video player does not use."`
- Longer than 3 hours:
  `"This video is longer than 3 hours and cannot be played."`
- Live stream / upcoming premiere:
  `"Live streams are not supported by G4 Video."`
- No known length:
  `"This video has no known length and cannot be played."`

---

### 8. `GET /stream/<token>.flv`

Streams the prepared video as live FLV (`GET` only; other methods return
`405`).  Starting a stream ends any previous active stream.

- Response headers: `Content-Type: video/x-flv`, `Cache-Control: no-store`,
  `Connection: close` (no `Content-Length`, no `Accept-Ranges`, no chunked
  transfer encoding).
- Two feeder threads fetch bounded pieces (starting at 256 KB and doubling up
  to 2 MB, 3 tries per request) into OS pipes for `ffmpeg`, which copies both
  streams into FLV, trims audio packets before `K`, and offsets timestamps by
  `-K`.
- Ends cleanly and reaps `ffmpeg` when the client disconnects, a newer
  `POST /api/stream` or `GET /stream/` arrives, nothing can be written for
  20 minutes, or `g4-server` stops.

---

## Errors

All API errors return `ok: false` and an `error` dictionary with `code` and
`message`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>error</key>
	<dict>
		<key>code</key>
		<string>login_required</string>
		<key>message</key>
		<string>YouTube no longer accepts the Pi's login. On the Pi, run ./setup.sh login.</string>
	</dict>
	<key>ok</key>
	<false/>
</dict>
</plist>
```

| `code` | HTTP status | Meaning |
|---|---:|---|
| `bad_request` | 400 (405 wrong method, 413 body > 4 KB) | Invalid ID, search text, parameter, method, or oversized body |
| `login_required` | 401 | YouTube login expired or missing; run `./setup.sh login` on the Pi |
| `not_available` | 404 | Track, playlist, or endpoint does not exist / unavailable / geo-blocked |
| `paused` | 429 | Rate-limited by YouTube or safety stop hit; message states local `HH:MM` |
| `youtube_changed` | 502 | Unexpected response or missing format; run `sudo /opt/g4music/bin/g4-update` |
| `offline` | 503 | Pi cannot reach YouTube (or fetch timed out after 10 minutes) |
| `disk_full` | 507 | Free storage below the safety floor |
| `internal` | 500 | Unexpected server error (no internal details exposed) |

---

## HTML pages (Safari 2)

Served by `g4-server` (proxied by nginx):

- `GET /` (optional `refresh=1`): start page with account name, search form, and playlists (or a friendly signed-out notice when `signed_out = yes`).
- `GET /playlist?id=<playlist_id>` (optional `page=<N>`, `refresh=1`): 100 tracks per page.
- `GET /search?q=<query>&kind=<songs|videos|albums>`: search results.
- `GET /play?id=<video_id>` (optional `pl=<playlist_id>&pos=<index>` or `next=<ids>`):
  auto-refreshes every 5 seconds while `waiting` or `loading`; when `ready`,
  shows cover, QuickTime plug-in, quality badge (`128 kbps` for itag 140),
  Previous/Next, "Open in iTunes", and a short ES3 script that advances to Next
  when playback ends.

---

## Dev server (`tests/dev_server.py`)

Offline fake YouTube server (default port `8085`):

```sh
python3 tests/dev_server.py
```

Trigger video IDs (also available as `PL_<code_name>` playlist IDs and
`trigger:<code_name>` search queries):

| Trigger ID | Error code | HTTP status |
|---|---|---:|
| `ERRloginreq` | `login_required` | 401 |
| `ERRnotavail` | `not_available` | 404 |
| `ERRpaused00` | `paused` | 429 |
| `ERRoffline0` | `offline` | 503 |
| `ERRytchange` | `youtube_changed` | 502 |
| `ERRdiskfull` | `disk_full` | 507 |
| `ERRinternal` | `internal` | 500 |
| `ERRvidlogin` | `not_available` (video needs login) | 404 |
| `ERRvidlong0` | `not_available` (video > 3 hours) | 404 |
| `ERRvidlive0` | `not_available` (live stream) | 404 |

Real YouTube mode (on the Pi, read-only venv, own data dir, signed out):

```sh
/opt/g4music/venv/bin/python3 tests/dev_server.py --real --data-dir ~/g4dev/data --port 8082
```

# Sunflower Developer Guide

This guide explains how Sunflower's pieces fit together, how to run the offline
test suites, how to plug in another AI provider for **G4 Chat**, and how to
replace the music backend behind **G4 Music**.

---

## 1. Overview

### Who talks to whom

```
PowerPC Mac (10.77.0.2, Mac OS X 10.4.11 Tiger, offline)
  |
  |  Direct Ethernet cable (HTTP/1.1, port 8080 only)
  v
Raspberry Pi nginx (10.77.0.1:8080)
  |-- /media/, /drop/           --> static files under /var/lib/g4music/
  |-- /, /playlist, /search,
  |   /play, /api/*, /stream/*  --> g4-server (127.0.0.1:8081, user g4music)
  +-- /api/chat/*               --> g4-chat   (127.0.0.1:8082, user g4chat)
```

- **Mac apps (`app/`):** three native Objective-C 1.0 Cocoa apps built for
  Tiger (`gcc 4.0.1`):
  - `app/` — **G4 Music** (QuickTime 7 audio playback, library/search/artist
    views, local playlists, opt-in private playlist save).
  - `app/video/` — **G4 Video** (live 240p FLV streaming via MPlayer
    `-slave` + shared memory, on-demand MPlayer download from the Pi).
  - `app/chat/` — **G4 Chat** (Minds window with animated marbles, glossy
    speech bubbles, long-poll streaming, and IPC actions to G4 Music / G4 Video).
- **Pi music & video server (`pi/bin/g4-server`, `pi/lib/`):** Python stdlib
  HTTP server serving Apple XML property lists (and `?format=json` for tests).
  Downloads/repackages audio via `pi/bin/g4-fetch` and streams live FLV via
  `pi/lib/videostream.py`.
- **Pi chat service (`pi/bin/g4-chat`, `pi/lib/chat_*.py`):** Independent
  Python stdlib HTTP server managing Minds (`chat_minds.py`), history and rate
  limits (`chat_store.py`), action validation (`chat_actions.py`), and the
  configured AI backend runner (`chat_agy.py`, `chat_echo.py`).

### Running the tests and offline dev server

All automated tests run completely offline using fakes (no YouTube, no real
`agy`, no external network downloads).

```sh
# Python unit & integration tests (Python 3.9+, Linux or macOS)
python3 -m unittest discover -s tests -v

# macOS Cocoa compilation, Tiger 10.4 static checks, and UI behaviour tests
sh app/tests/run.sh

# ShellCheck (if installed)
shellcheck setup.sh tools/imac/g4build.sh app/video/Resources/get-mplayer.sh
```

To test the Mac apps or an HTTP client locally without a Raspberry Pi or
YouTube access, start the offline fake server:

```sh
python3 tests/dev_server.py --port 8085
```

Pass `--fake-delay 0.4` to simulate download time or `--dead-login` to test
expired-cookie handling. Trigger IDs (`ERRnotavail`, `ERRpaused00`,
`ERRoffline0`, `PL_login_required`, etc.) exercise every error path without
network access.

---

## 2. Adding another AI provider to G4 Chat

By default, `g4-chat` uses the Antigravity CLI (`backend = agy` in
`/etc/g4chat.conf`). A tiny reference backend (`pi/lib/chat_echo.py`) is
included and exercised by the unit tests so you can see the exact contract.

### Configuration and registration

1. Create a new runner module in `pi/lib/`, e.g. `pi/lib/chat_myprovider.py`.
   `setup.sh` automatically installs all `pi/lib/chat*.py` files to
   `/opt/g4music/lib/`.
2. Add your backend name (lowercase) to `KNOWN_BACKENDS` in
   `pi/lib/chat_config.py`. Unknown values in `/etc/g4chat.conf` are refused at
   startup with `ChatConfigError`.
3. Wire your runner class in `create_runner(cfg, log_fn=None, clock=None)` in
   `pi/lib/chat_service.py`:

   ```python
   def create_runner(cfg, log_fn=None, clock=None):
       backend = getattr(cfg, "backend", "agy")
       if backend == "agy":
           return chat_agy.AgyRunner(cfg, log_fn=log_fn, clock=clock)
       if backend == "echo":
           return chat_echo.EchoRunner(cfg, log_fn=log_fn, clock=clock)
       if backend == "myprovider":
           return chat_myprovider.MyProviderRunner(cfg, log_fn=log_fn, clock=clock)
       raise chat_config.ChatConfigError("unknown backend: %r" % (backend,))
   ```

4. Set `backend = myprovider` (and any `model = ...`) in `/etc/g4chat.conf`.
5. Put API keys or credentials in **`/etc/g4chat.env`** (owned by `root:root`,
   mode `0600`), never in `/etc/g4chat.conf`, the repository, or logs.
   `pi/etc/systemd/g4-chat.service` includes `EnvironmentFile=-/etc/g4chat.env`,
   so systemd passes those environment variables to `g4-chat` at startup.
6. Run `./setup.sh chat`. When `backend` is not `agy`, `setup.sh chat` skips
   installing `agy` and skips the `agy` lock test, installs your files and
   nginx drop-in, starts `g4-chat.service`, and runs the live localhost smoke
   test (`POST http://127.0.0.1:8082/internal/smoke?format=json`).

### Runner interface

`ChatService` expects a runner object initialized with
`Runner(cfg, log_fn=None, clock=None)` implementing seven methods:

1. **`run_turn(self, buddy, text, conversation_id="", on_delta=None, on_searching=None)`**

   Called synchronously from a background worker thread. Streams incremental
   text chunks via `on_delta(chunk_str)` (optional; if omitted or only the final
   answer is available, returning `text` in the result dict still works) and
   optionally notifies web-search activity via `on_searching()`.

   **`buddy` dict fields:**
   - `id` (`str`): Mind ID (`"g4"`, `"dj"`, `"translator"`, `"_smoke"`, or `"m_<8hex>"`)
   - `agent` (`str`): agent filename stem (matches `id` for normal Minds, or a
     built-in agent name such as `"translator"` during `/internal/smoke`)
   - `name` (`str`), `status` (`str`), `marble` (`str`), `voice` (`str`)
   - `web_search` (`bool`): whether web search is allowed for this Mind
   - `actions` (`bool`): whether music/video `ACTION` lines are allowed
   - `builtin` (`bool`): `True` for built-in Minds, `False` for user Minds
   - `workspace_dir` (`str`): directory containing `.agents/agents/<agent>.md`
   - `instructions` (`str`): raw user instructions for custom Minds (empty for built-ins)

   **Return dict (all 6 keys required):**
   ```python
   {
       "ok": True,                # bool: True on normal completion
       "text": "Plain text...",   # str: complete assistant reply
       "conversation_id": "id",   # str: opaque backend conversation handle
       "error_code": None,        # str or None (e.g. "stopped", "timeout", "assistant_error")
       "error_message": None,     # str or None (user-facing error message)
       "stopped": False,          # bool: True if aborted by stop_buddy()
   }
   ```

2. **`stop_buddy(self, buddy_id)`** — Abort any in-flight turn for `buddy_id`
   promptly (and mark a pending stop if the turn is still starting). Return
   `True` if an active turn was interrupted, else `False`.
3. **`clear_pending_stop(self, buddy_id)`** — Clear any stale pending-stop flag
   right before `ChatService` launches a new worker thread for `buddy_id`.
4. **`close_buddy(self, buddy_id)`** — Release any idle process/connection held
   for `buddy_id` (called on Mind update, delete, or Start Over).
5. **`close_all(self)`** — Clean shutdown when `g4-chat` stops.
6. **`delete_conversation(self, conversation_id)`** — Best-effort cleanup of
   backend-side conversation state when a user clicks Start Over, edits a Mind,
   or deletes a Mind.
7. **`active_process_count(self)`** — Return the current number of active
   workers/processes (integer, used for diagnostics and tests).

### Things that are not obvious

- **Worker thread & concurrency:** `ChatService._run_turn_thread` runs
  `run_turn` in a daemon thread (up to `cfg.max_active_processes` concurrent
  Minds). Your runner must be thread-safe.
- **Stop must work at any time:** `stop_buddy(buddy_id)` is called on an HTTP
  handler thread while `run_turn` is blocked on network I/O or a subprocess.
  Set a cancellation event/flag and close the active socket or terminate the
  subprocess so `run_turn` returns quickly with `{"ok": False, "stopped": True, ...}`.
- **Conversation memory belongs to the backend:** `ChatStore` persists visible
  chat messages for display in G4 Chat and stores one opaque `conversation_id`
  per Mind (cleared on Start Over, Mind edit, or after
  `cfg.conversation_idle_hours`). A stateless HTTP API backend can store its
  own message list in memory (or in `cfg.var_dir`) keyed by `conversation_id`,
  or pass a provider conversation/response ID back in `conversation_id`.
- **Where Mind instructions live:** Every Mind (both built-in and user-created)
  has a Markdown agent file at:
  `os.path.join(buddy["workspace_dir"], ".agents", "agents", buddy["agent"] + ".md")`
  (stripping the leading YAML `--- ... ---` frontmatter gives the full system
  prompt, including the plain-text Tiger rules and, when `actions` is enabled,
  `chat_actions.ACTIONS_PROMPT_RULES`).
- **Plain text for Tiger:** Filter streamed and final text through
  `chat_text.filter_assistant_text(...)` and cap output at `cfg.max_answer_chars`.
- **Never log chat content or secrets:** Log only Mind IDs, timings, character
  counts, and error codes — never user prompts, replies, or API keys.

### Lock-down rule (important)

**Text in, text out.** A chat backend must have:
- **No** local file reads or writes
- **No** shell command execution
- **No** arbitrary URL fetching
- **No** MCP servers or external plugins
- **At most** web search, and only when `buddy["web_search"]` is `True`

A plain HTTPS LLM API called without tool/function declarations meets this
rule automatically (with optional built-in web search enabled only when
`buddy["web_search"]` is `True`). If you wrap a command-line coding assistant
instead of an API, you must preserve all four protection layers described in
[docs/design.md](design.md) (locked agent frontmatter, root-owned deny rules,
runtime tool-event process killer, and systemd confinement) and pass a real
lock test on the Pi before enabling it.

### App control stays checked `ACTION` lines

Never give an AI provider direct tool access to G4 Music, G4 Video, or macOS
IPC. Keep the existing three-stage checked contract:
1. The Mind's prompt asks the model to append at most one `ACTION {...}` JSON
   line when the user explicitly requests playback/search/playlist control.
2. `ChatService` filters streamed deltas through `chat_actions.StreamActionFilter`
   and validates the final line with `chat_actions.extract_and_validate_action`
   (discarding actions whenever `buddy["actions"]` is `False`).
3. G4 Chat (`app/chat/ChatActions.m`) and the receiving app (`app/G4IPC.h`)
   each validate the payload again before acting.

---

## 3. Adding another music source

For **G4 Music**, the HTTP API served on `127.0.0.1:8081` (specified in
[docs/api.md](api.md)) is the entire contract. If you write a replacement
service that listens on `127.0.0.1:8081` (or point nginx's `/api/` and `/media/`
locations at it), **nginx and G4 Music.app do not need to change at all**.

### Endpoints G4 Music requires

| Endpoint | Purpose |
|---|---|
| `GET /api/status` | Server status, `login` (`"ok"` or `"signed_out"`), `can_save_playlists` (`false` if saving is unsupported), cache stats |
| `GET /api/playlists` | Sidebar playlists list (`id`, `title`, optional `count`) |
| `GET /api/playlist?id=<id>` | Tracks in a playlist or album (`id`, `title`, `artist`, `album`, `duration`, `playable`, `cached`) |
| `GET /api/search?q=<q>&kind=songs\|albums\|artists` | Search songs, albums, or artists |
| `GET /api/artist?id=<id>` | Artist name, top `tracks`, and `albums` |
| `POST /api/prepare` | Start preparing `id` (and optional `next` prefetch IDs); return track states |
| `GET /api/track?id=<id>` | Poll track state (`waiting`, `loading`, `ready` with `/media/...` URL, or `error`) |
| `GET /media/<id>.m4a` (and optional `.jpg`) | Static audio & cover art with HTTP `Range` (`206 Partial Content`) support |

- **Optional:** `POST /api/match` (form body `artist` + `title`) enables
  chat-built playlists in G4 Music.
- **Skipping playlist saving:** return `"can_save_playlists": false` in
  `GET /api/status` and omit `POST /api/library/create`. G4 Music will
  automatically disable the *Save to YouTube Music...* button.

### Pitfalls to watch for

1. **ID formats:** G4 Music and `pi/lib/ids.py` expect track IDs to be
   **exactly 11 characters** matching `[A-Za-z0-9_-]{11}`, artist IDs to be
   **24 characters** starting with `UC` (`UC[A-Za-z0-9_-]{22}`), and playlist
   IDs to match `[A-Za-z0-9_-]{2,64}`. Backends like Navidrome, Jellyfin, or a
   local file scanner should maintain a deterministic bidirectional mapping
   between native IDs and valid 11-character / `UC...` IDs.
2. **Tiger QuickTime 7 audio format:** Audio served under `/media/` must be
   plain **MP3** or non-fragmented **AAC/M4A** with the `moov` atom before
   `mdat` (`ffmpeg -c copy -movflags +faststart`, no `moof` boxes — see
   `pi/lib/mp4check.py`) and HTTP byte-range support (`Accept-Ranges: bytes`,
   `206 Partial Content`). QuickTime 7 on Tiger stalls on fragmented MP4 or
   files with `moov` at the end.
3. **XML property lists by default:** G4 Music parses Apple XML plists
   (`Content-Type: application/xml; charset=utf-8`), which cannot encode
   `None`/`null` values and reject C0/C1 control characters. Omit unknown
   optional keys and clean text (see `pi/lib/ids.py` `clean_plist_value`).
4. **Hardcoded UI strings:** A few labels and status messages in `G4 Music.app`
   still say "YouTube" or "YouTube Music" (for example, login notices and the
   disabled save button).

### What fits well (and what does not)

- **Good fit:** **Navidrome**, **Jellyfin**, **Subsonic-compatible servers**,
  or a **local audio folder** on the Pi or NAS. Tracks have fixed lengths,
  metadata, cover art, and standard MP3/AAC files (or can be transcoded on the
  Pi to fast-start AAC/MP3).
- **Needs Mac app changes:** **Internet radio / live audio streams**. G4 Music
  expects tracks with a known finite duration, seeks within a file, and
  advances to the next track when QuickTime reaches the end.
- **Poor fit:** **Copy-protected / DRM streaming services** such as Spotify or
  Apple Music. Sunflower does not bypass DRM or copy protection.

### G4 Video is separate

G4 Video talks to its own endpoints on the same server:
`GET /api/search?kind=youtube|channels`, `GET /api/channel`, `GET /api/thumbs`,
`POST /api/stream`, and `GET /stream/<token>.flv`. Replacing the music backend
does not require changing G4 Video, and vice versa.

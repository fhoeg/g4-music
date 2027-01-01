# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""YouTube Music metadata access, login handling, and fixed field extraction.

Standard library only at import time; ytmusicapi is imported lazily when a
real client is opened, so all parsing, auth-header generation, caching and
login-state logic can be unit-tested offline on Python 3.9+.

Security rules:
- Never expose or log raw ytmusicapi exception texts (they can contain raw
  responses or tokens).
- Never pass raw ytmusicapi track/playlist dicts through: copy a fixed
  allowlist of fields only (drops feedbackTokens, signed URLs, etc.).
- Check login with get_account_info() (get_library_playlists() returns an
  empty list on a dead login instead of an error).
- Send a normal browser User-Agent header.
- At most one ytmusicapi request runs at a time (serialized by a lock).
"""

import hashlib
import os
import re
import threading
import time
from collections import OrderedDict

import cookies as cookies_mod
import ids
import songmatch

ORIGIN = "https://music.youtube.com"
BROWSER_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"
)

LOGIN_REQUIRED_MESSAGE = (
    "YouTube no longer accepts the Pi's login. On the Pi, "
    "run ./setup.sh login."
)

SIGNED_OUT_PLAYLISTS_MESSAGE = (
    "Playlists need a login. Use Search to play songs, "
    "or run ./setup.sh login on the Pi."
)

ERROR_HTTP_STATUS = {
    "bad_request": 400,
    "login_required": 401,
    "not_available": 404,
    "paused": 429,
    "save_refused": 409,
    "save_unknown": 502,
    "offline": 503,
    "youtube_changed": 502,
    "disk_full": 507,
    "internal": 500,
}

DEFAULT_ERROR_MESSAGES = {
    "bad_request": "Invalid request.",
    "login_required": LOGIN_REQUIRED_MESSAGE,
    "not_available": (
        "This item is not available (removed, private, or blocked in "
        "this country)."
    ),
    "paused": "YouTube or the safety stop is slowing us down; try again later.",
    "save_refused": "Could not save playlist; nothing was created.",
    "save_unknown": "YouTube did not confirm. Check your playlists before saving again.",
    "offline": "The Pi cannot reach YouTube right now.",
    "youtube_changed": "YouTube returned an unexpected answer; run g4-update.",
    "disk_full": "The Pi's storage is full; free space is below the safety limit.",
    "internal": "An internal error occurred on the Pi.",
}

VALID_SEARCH_KINDS = ("songs", "videos", "albums", "artists")

ARTIST_TRACKS_LIMIT = 100
ARTIST_ALBUMS_LIMIT = 100
ARTIST_SONGS_REQUEST_LIMIT = 1

MATCH_CACHE_TTL_SECONDS = 3600
MATCH_CACHE_MAX_ENTRIES = 1000
MATCH_MAX_PER_HOUR = 150
MATCH_MAX_ARTIST_CHARS = 80
MATCH_MAX_TITLE_CHARS = 120

_DIGITS_RE = re.compile(r"[0-9]+")


def error_status(code):
    return ERROR_HTTP_STATUS.get(code, 500)


def error_message(code, detail=None):
    if detail:
        return ids.clean_text(detail)
    return DEFAULT_ERROR_MESSAGES.get(code, DEFAULT_ERROR_MESSAGES["internal"])


def format_paused_message(until_ts):
    """Human-readable paused message mentioning local HH:MM."""
    try:
        hhmm = time.strftime("%H:%M", time.localtime(until_ts))
        return (
            "YouTube or the safety stop is slowing us down; paused until %s."
            % hhmm
        )
    except (TypeError, ValueError, OSError):
        return DEFAULT_ERROR_MESSAGES["paused"]


class YtDataError(Exception):
    """Sanitized error with a fixed API error code and user message."""

    def __init__(self, code, message=None):
        self.code = code
        self.message = error_message(code, message)
        super(YtDataError, self).__init__(self.message)

    @property
    def http_status(self):
        return error_status(self.code)


# --- auth & client creation (shared with g4-probe) ---------------------------

def build_auth(cookie_list, now=None):
    """Build ytmusicapi browser auth headers in memory (no secrets on disk).

    Raises YtDataError("login_required") if __Secure-3PAPISID is absent.
    """
    apisid = cookies_mod.find(cookie_list, cookies_mod.APISID_COOKIE)
    if apisid is None or not apisid.value:
        raise YtDataError("login_required")
    ts = str(int(time.time() if now is None else now))
    digest = hashlib.sha1(
        " ".join((apisid.value, ts, ORIGIN)).encode("utf-8")
    ).hexdigest()
    return {
        "User-Agent": BROWSER_USER_AGENT,
        "Accept": "*/*",
        "Accept-Language": "en-US,en;q=0.5",
        "Authorization": "SAPISIDHASH %s %s" % (ts, digest),
        "Cookie": cookies_mod.cookie_header(cookie_list),
        "Content-Type": "application/json",
        "X-Origin": ORIGIN,
        "Origin": ORIGIN,
        "X-Goog-Api-Format-Version": "1",
    }


def load_cookie_auth(cookie_path, now=None):
    """Read cookie_path, filter youtube.com cookies, return auth dict."""
    if not cookie_path or not os.path.isfile(cookie_path):
        raise YtDataError("login_required")
    try:
        with open(cookie_path, "r", encoding="utf-8", errors="strict") as f:
            text = f.read()
        cookie_list = cookies_mod.parse(text, require_header=False)
    except (OSError, UnicodeDecodeError, cookies_mod.CookieFileError):
        raise YtDataError("login_required")
    kept = cookies_mod.filter_youtube(cookie_list)
    return build_auth(kept, now=now)


def open_client(cookie_path, brand_account=None, ytmusic_cls=None,
                signed_out=False):
    """Construct a YTMusic instance (authenticated unless signed_out=True)."""
    if ytmusic_cls is None:
        try:
            from ytmusicapi import YTMusic as ytmusic_cls
        except ImportError:
            raise YtDataError("internal", "ytmusicapi is not installed.")
    if signed_out:
        client = ytmusic_cls()
        _apply_user_agent(client)
        return client
    auth = load_cookie_auth(cookie_path)
    user = (brand_account or "").strip() or None
    if user:
        try:
            client = ytmusic_cls(auth=auth, user=user)
        except TypeError:
            client = ytmusic_cls(auth=auth)
    else:
        client = ytmusic_cls(auth=auth)
    _apply_user_agent(client)
    return client


def _response_status_hook(response, *args, **kwargs):
    """Catch HTTP 429 / 404 before ytmusicapi 1.12.5 calls response.json().

    ytmusicapi parses JSON before checking status_code, so an HTML 429 rate-
    limit page or 404 error page would otherwise raise a JSON decode error
    and look like youtube_changed.
    """
    status = getattr(response, "status_code", 200)
    if status == 429:
        raise YtDataError("paused")
    if status == 404:
        raise YtDataError("not_available")
    return response


def _apply_user_agent(client):
    """Set browser User-Agent and status hook on ytmusicapi's session."""
    try:
        headers = getattr(client, "headers", None)
        if isinstance(headers, dict):
            headers["User-Agent"] = BROWSER_USER_AGENT
        session = getattr(client, "_session", None)
        if session is not None:
            if hasattr(session, "headers"):
                session.headers["User-Agent"] = BROWSER_USER_AGENT
            hooks = getattr(session, "hooks", None)
            if isinstance(hooks, dict):
                resp_hooks = hooks.setdefault("response", [])
                if _response_status_hook not in resp_hooks:
                    resp_hooks.append(_response_status_hook)
    except Exception:
        pass


# --- fixed field extraction (never pass raw dicts through) -------------------

def parse_count(value):
    """Parse a playlist track count (int or numeric string) or return None."""
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if value >= 0 else None
    if isinstance(value, str):
        digits = "".join(_DIGITS_RE.findall(value))
        if digits:
            try:
                return int(digits)
            except ValueError:
                return None
    return None


def parse_duration_seconds(raw_item):
    """Extract duration in whole seconds, or None if unknown."""
    sec = raw_item.get("duration_seconds")
    if isinstance(sec, (int, float)) and not isinstance(sec, bool) and sec >= 0:
        return int(round(sec))
    dur = raw_item.get("duration")
    if isinstance(dur, str):
        parts = dur.strip().split(":")
        if 2 <= len(parts) <= 3 and all(p.isdigit() for p in parts):
            total = 0
            for p in parts:
                total = total * 60 + int(p)
            return total
    return None


def _join_artists(raw_artists):
    if not isinstance(raw_artists, list):
        return ""
    names = []
    for entry in raw_artists:
        if isinstance(entry, dict):
            name = ids.clean_text(entry.get("name"))
            if name:
                names.append(name)
        elif isinstance(entry, str):
            name = ids.clean_text(entry)
            if name:
                names.append(name)
    return ", ".join(names)


def _extract_album_name(raw_album):
    if isinstance(raw_album, dict):
        return ids.clean_text(raw_album.get("name"))
    if isinstance(raw_album, str):
        return ids.clean_text(raw_album)
    return ""


def extract_track(raw_item, cached_ids=None):
    """Copy only allowed track fields.  Returns None if invalid."""
    if not isinstance(raw_item, dict):
        return None
    vid = raw_item.get("videoId")
    if not ids.is_video_id(vid):
        return None
    title = ids.clean_text(raw_item.get("title")) or vid
    track = {
        "id": vid,
        "title": title,
        "playable": bool(raw_item.get("isAvailable", True)),
        "cached": bool(cached_ids and vid in cached_ids),
    }
    artist = _join_artists(raw_item.get("artists"))
    if artist:
        track["artist"] = artist
    album = _extract_album_name(raw_item.get("album"))
    if album:
        track["album"] = album
    duration = parse_duration_seconds(raw_item)
    if duration is not None:
        track["duration"] = duration
    return track


def extract_playlists(raw_list):
    """Copy only allowed playlist summary fields; Liked Music (LM) first."""
    if not isinstance(raw_list, list):
        raise YtDataError("youtube_changed")
    seen = set()
    liked = []
    others = []
    for item in raw_list:
        if not isinstance(item, dict):
            continue
        pid = item.get("playlistId")
        if not ids.is_playlist_id(pid) or pid in seen:
            continue
        seen.add(pid)
        title = ids.clean_text(item.get("title")) or pid
        entry = {"id": pid, "title": title}
        count = parse_count(item.get("count"))
        if count is not None:
            entry["count"] = count
        if pid == "LM":
            liked.append(entry)
        else:
            others.append(entry)
    return liked + others


def extract_playlist(raw_playlist, playlist_id, cached_ids=None, limit=2000):
    """Copy only allowed playlist detail fields and up to `limit` tracks."""
    if not isinstance(raw_playlist, dict):
        raise YtDataError("youtube_changed")
    title = ids.clean_text(raw_playlist.get("title")) or playlist_id
    raw_tracks = raw_playlist.get("tracks")
    if raw_tracks is None:
        raw_tracks = []
    if not isinstance(raw_tracks, list):
        raise YtDataError("youtube_changed")
    tracks = []
    for item in raw_tracks:
        if len(tracks) >= limit:
            break
        t = extract_track(item, cached_ids=cached_ids)
        if t is not None:
            tracks.append(t)
    return {
        "id": playlist_id,
        "title": title,
        "tracks": tracks,
    }


def extract_album(raw_item, default_artist=None):
    """Copy only allowed album fields (id is playlistId or audioPlaylistId)."""
    if not isinstance(raw_item, dict):
        return None
    pid = raw_item.get("playlistId")
    if not ids.is_playlist_id(pid):
        pid = raw_item.get("audioPlaylistId")
    if not ids.is_playlist_id(pid):
        return None
    title = ids.clean_text(raw_item.get("title")) or pid
    entry = {"id": pid, "title": title}
    artist = _join_artists(raw_item.get("artists"))
    if not artist and default_artist:
        artist = ids.clean_text(default_artist)
    if artist:
        entry["artist"] = artist
    year = ids.clean_text(raw_item.get("year"))
    if year:
        entry["year"] = year
    return entry


def extract_artist_result(raw_item):
    """Copy only allowed artist search fields ({id, name})."""
    if not isinstance(raw_item, dict):
        return None
    bid = raw_item.get("browseId")
    if not ids.is_channel_id(bid):
        return None
    name = ids.clean_text(raw_item.get("artist"))
    if not name:
        name = _join_artists(raw_item.get("artists"))
    if not name:
        name = ids.clean_text(raw_item.get("name"))
    if not name:
        name = bid
    return {"id": bid, "name": name}


def extract_artist_tracks(raw_list, cached_ids=None, limit=ARTIST_TRACKS_LIMIT):
    """Extract up to `limit` clean tracks for an artist page."""
    if not isinstance(raw_list, list):
        return []
    tracks = []
    for item in raw_list:
        if len(tracks) >= limit:
            break
        t = extract_track(item, cached_ids=cached_ids)
        if t is not None:
            tracks.append(t)
    return tracks


def extract_artist_albums(raw_list, artist_name="", limit=ARTIST_ALBUMS_LIMIT):
    """Extract up to `limit` deduplicated albums for an artist page."""
    if not isinstance(raw_list, list):
        return []
    seen = set()
    albums = []
    for item in raw_list:
        if len(albums) >= limit:
            break
        entry = extract_album(item, default_artist=artist_name)
        if entry is not None and entry["id"] not in seen:
            seen.add(entry["id"])
            albums.append(entry)
    return albums


def extract_search_results(raw_list, kind, cached_ids=None):
    """Extract search results for songs, videos, albums, or artists."""
    if kind not in VALID_SEARCH_KINDS:
        raise YtDataError("bad_request", "Invalid search kind.")
    if not isinstance(raw_list, list):
        raise YtDataError("youtube_changed")
    results = []
    if kind == "albums":
        seen = set()
        for item in raw_list:
            entry = extract_album(item)
            if entry is not None and entry["id"] not in seen:
                seen.add(entry["id"])
                results.append(entry)
    elif kind == "artists":
        seen = set()
        for item in raw_list:
            entry = extract_artist_result(item)
            if entry is not None and entry["id"] not in seen:
                seen.add(entry["id"])
                results.append(entry)
    else:
        for item in raw_list:
            track = extract_track(item, cached_ids=cached_ids)
            if track is not None:
                results.append(track)
    return results


# --- exception classification (never leak raw texts) -------------------------

def _extract_http_status(exc):
    """Best-effort HTTP status code extraction from an exception or its cause."""
    for cur in (exc, getattr(exc, "__cause__", None),
                getattr(exc, "__context__", None)):
        if cur is None:
            continue
        resp = getattr(cur, "response", None)
        if resp is not None:
            code = getattr(resp, "status_code", None)
            if isinstance(code, int):
                return code
    # Only the status ytmusicapi itself puts in front ("Server returned
    # HTTP 429: ..."). Never search the whole text: parser errors carry the
    # raw response, and any "429" in it used to pause all fetching for an hour.
    if isinstance(exc, (KeyError, IndexError, TypeError, ValueError,
                        AttributeError)):
        return None
    m = re.match(r"(?:Server returned )?HTTP\s+(\d{3})\b", str(exc))
    if m:
        return int(m.group(1))
    return None


def classify_exception(exc, is_account_check=False, is_playlist=False):
    """Map an arbitrary ytmusicapi/requests exception to a YtDataError."""
    if isinstance(exc, YtDataError):
        return exc
    if is_account_check and isinstance(exc, KeyError):
        return YtDataError("login_required")

    cls_names = " ".join(c.__name__.lower() for c in type(exc).__mro__)
    if any(k in cls_names for k in (
        "connectionerror", "timeout", "socket", "gaierror", "sslerror",
        "proxyerror", "urlerror",
    )) or isinstance(exc, (ConnectionError, TimeoutError)):
        return YtDataError("offline")

    status = _extract_http_status(exc)
    if status == 429:
        return YtDataError("paused")
    if status == 401:
        return YtDataError("login_required")
    if status == 403:
        # On a playlist or search, a single forbidden item must NOT lock out
        # the whole server; callers verify login with get_account_info() first.
        return YtDataError("login_required" if is_account_check else "not_available")
    if status == 404:
        return YtDataError("not_available")
    if is_playlist:
        low = str(exc).lower()
        if status == 400 or any(p in low for p in (
            "not found", "does not exist", "unavailable", "cannot find",
            "requested entity was not found", "invalid argument",
        )):
            return YtDataError("not_available")
    if isinstance(exc, (KeyError, TypeError, ValueError, AttributeError)):
        return YtDataError("youtube_changed")
    return YtDataError("youtube_changed")


# --- stateful service (serialized access + 10-min TTL cache) -----------------

class YtDataService(object):
    """Serialized, cached access to YouTube Music with login tracking."""

    def __init__(self, cookie_path, brand_account="", ttl_seconds=600,
                 allow_signed_out=False, client_factory=None, clock=None,
                 on_rate_limited=None, pause_check=None):
        self.cookie_path = cookie_path
        self.brand_account = (brand_account or "").strip()
        self.ttl_seconds = ttl_seconds
        self.allow_signed_out = bool(allow_signed_out)
        self._client_factory = client_factory
        self._clock = clock or time.monotonic
        self._on_rate_limited = on_rate_limited
        self._pause_check = pause_check

        self._api_lock = threading.Lock()
        self._state_lock = threading.Lock()

        self._client = None
        self._signed_out_client = None
        self._cookie_token = None
        self._apisid_hash = None
        self._login_state = "unknown"   # "unknown" | "ok" | "login_required"
        self._account_name = ""

        # Memory cache: key -> (stored_at_monotonic, value)
        self._playlists_cache = None
        self._playlist_cache = {}       # playlist_id -> (stored_at, dict)
        self._artist_cache = {}         # artist_id -> (stored_at, dict)
        self._match_cache = OrderedDict()  # (norm_artist, norm_title) -> (stored_at, track_or_None)
        self._match_times = []          # monotonic timestamps of uncached match requests

    def _current_token(self):
        return cookies_mod.file_token(self.cookie_path)

    def _sync_cookie_token_locked(self):
        """Notice cookie file updates without restarting.

        Distinguishes routine cookie rotation by g4-fetch (same session
        __Secure-3PAPISID while login_state is 'ok') from a newly installed
        cookie file (after login_required or with a different session):
        - Routine rotation drops only the cached client handle so the next
          API call reads the refreshed cookies, while keeping login_state,
          account_name, and the 10-minute playlist cache intact.
        - A new login/session (or recovery from login_required) resets
          login_state to 'unknown' and clears caches.
        """
        token = self._current_token()
        if token != self._cookie_token:
            self._cookie_token = token
            self._client = None
            new_apisid = (cookies_mod.apisid_fingerprint(self.cookie_path)
                          if token is not None else None)
            same_ok_session = (
                self._login_state == "ok"
                and new_apisid is not None
                and self._apisid_hash is not None
                and new_apisid == self._apisid_hash
            )
            if not same_ok_session:
                self._apisid_hash = new_apisid
                self._login_state = "unknown"
                self._account_name = ""
                self._playlists_cache = None
                self._playlist_cache.clear()
        return token

    def get_login_info(self):
        """Return (login_state, account_name) without hitting YouTube."""
        with self._state_lock:
            if self.allow_signed_out:
                return "signed_out", ""
            self._sync_cookie_token_locked()
            return self._login_state, self._account_name

    def is_login_blocked(self):
        """True if login is known dead for the current cookie file."""
        with self._state_lock:
            self._sync_cookie_token_locked()
            return self._login_state == "login_required"

    def mark_login_required(self):
        """Mark the current cookie file as dead until replaced on disk."""
        with self._state_lock:
            self._sync_cookie_token_locked()
            self._login_state = "login_required"
            self._account_name = ""
            self._client = None
            self._playlists_cache = None
            self._playlist_cache.clear()

    def _get_auth_client_locked(self):
        """Must be called with _api_lock held."""
        with self._state_lock:
            self._sync_cookie_token_locked()
            if self._login_state == "login_required":
                raise YtDataError("login_required")
            if self._client is not None:
                return self._client
        try:
            if self._client_factory is not None:
                client = self._client_factory(
                    self.cookie_path, self.brand_account, signed_out=False)
            else:
                client = open_client(
                    self.cookie_path, self.brand_account, signed_out=False)
        except Exception as exc:
            # ytmusicapi's YTMusic() constructor makes a network request
            # (visitor ID), so ConnectionError/Timeout can be raised here.
            err = classify_exception(exc)
            if err.code == "login_required":
                self.mark_login_required()
            raise err
        with self._state_lock:
            self._client = client
        return client

    def _get_public_client_locked(self):
        """Return an unauthenticated YTMusic client for signed-out mode."""
        if self._signed_out_client is None:
            try:
                if self._client_factory is not None:
                    self._signed_out_client = self._client_factory(
                        None, "", signed_out=True)
                else:
                    self._signed_out_client = open_client(
                        None, "", signed_out=True)
            except Exception as exc:
                raise classify_exception(exc)
        return self._signed_out_client

    def _handle_rate_limit(self, err):
        if err.code == "paused":
            if self._on_rate_limited is not None:
                try:
                    self._on_rate_limited()
                except Exception:
                    pass
            return YtDataError("paused", format_paused_message(time.time() + 3600))
        return err

    def _verify_account_locked(self, client):
        """Verify login via get_account_info() with _api_lock held."""
        try:
            info = client.get_account_info()
        except Exception as exc:
            err = classify_exception(exc, is_account_check=True)
            if err.code == "login_required":
                self.mark_login_required()
            raise self._handle_rate_limit(err)
        if not isinstance(info, dict):
            self.mark_login_required()
            raise YtDataError("login_required")
        name = ids.clean_text(info.get("accountName"))
        if not name:
            self.mark_login_required()
            raise YtDataError("login_required")
        apisid_hash = cookies_mod.apisid_fingerprint(self.cookie_path)
        with self._state_lock:
            self._login_state = "ok"
            self._account_name = name
            if apisid_hash is not None:
                self._apisid_hash = apisid_hash
        return name

    def check_login(self):
        """Verify the login via get_account_info(); returns account_name.

        Raises YtDataError("login_required") on dead login and stops
        subsequent YouTube calls until the cookie file changes on disk.
        """
        with self._api_lock:
            client = self._get_auth_client_locked()
            return self._verify_account_locked(client)

    def get_playlists(self, refresh=False):
        """Return the account's playlists, Liked Music (LM) first."""
        if self.allow_signed_out:
            return []
        now = self._clock()
        with self._state_lock:
            self._sync_cookie_token_locked()
            if self._login_state == "login_required":
                raise YtDataError("login_required")
            if (not refresh and self._playlists_cache is not None
                    and (now - self._playlists_cache[0]) < self.ttl_seconds):
                return list(self._playlists_cache[1])

        with self._api_lock:
            # Always verify login via get_account_info() before trusting
            # get_library_playlists(), which returns [] on a dead login
            # even if login_state was previously 'ok'.
            client = self._get_auth_client_locked()
            self._verify_account_locked(client)

            try:
                raw = client.get_library_playlists(limit=200)
            except Exception as exc:
                err = classify_exception(exc)
                if err.code == "paused":
                    raise self._handle_rate_limit(err)
                if err.code in ("login_required", "youtube_changed", "not_available"):
                    self._verify_account_locked(client)
                    if err.code == "login_required":
                        raise YtDataError("youtube_changed")
                raise err

            playlists = extract_playlists(raw)
            with self._state_lock:
                self._playlists_cache = (self._clock(), playlists)
            return list(playlists)

    def get_playlist(self, playlist_id, refresh=False, cached_ids=None):
        """Return playlist metadata and up to 2000 tracks."""
        pid = ids.parse_playlist_id(playlist_id)
        now = self._clock()
        with self._state_lock:
            self._sync_cookie_token_locked()
            if not self.allow_signed_out and self._login_state == "login_required":
                raise YtDataError("login_required")
            cached_entry = self._playlist_cache.get(pid)
            if (not refresh and cached_entry is not None
                    and (now - cached_entry[0]) < self.ttl_seconds):
                return _with_cached_flags(cached_entry[1], cached_ids)

        with self._api_lock:
            client = self._select_read_client_locked()
            if not self.allow_signed_out:
                with self._state_lock:
                    need_check = (self._login_state == "unknown")
                if need_check:
                    self._verify_account_locked(client)
            try:
                raw = client.get_playlist(pid, limit=2000)
            except Exception as exc:
                err = classify_exception(exc, is_playlist=True)
                if err.code == "paused":
                    raise self._handle_rate_limit(err)
                if (not self.allow_signed_out
                        and err.code in ("login_required", "youtube_changed",
                                         "not_available")):
                    # Confirm login with get_account_info() before reporting
                    # an item error or declaring the login dead.
                    self._verify_account_locked(client)
                    if err.code == "login_required":
                        raise YtDataError("not_available")
                raise err

            pl = extract_playlist(raw, pid, cached_ids=cached_ids, limit=2000)
            with self._state_lock:
                self._playlist_cache[pid] = (self._clock(), pl)
            return _with_cached_flags(pl, cached_ids)

    def get_cached_playlist(self, playlist_id):
        """Return a playlist from memory cache only (no network call)."""
        if not ids.is_playlist_id(playlist_id):
            return None
        with self._state_lock:
            entry = self._playlist_cache.get(playlist_id)
            if entry is None:
                return None
            return entry[1]

    def search(self, query, kind="songs", cached_ids=None):
        """Search YouTube Music for songs, videos, albums, or artists."""
        q = ids.validate_search_query(query)
        if kind not in VALID_SEARCH_KINDS:
            raise YtDataError("bad_request", "Invalid search kind.")
        if self._pause_check is not None:
            until_wall = self._pause_check()
            if until_wall is not None:
                raise YtDataError("paused", format_paused_message(until_wall))
        use_public = (kind == "artists") or self.allow_signed_out
        if not use_public:
            with self._state_lock:
                self._sync_cookie_token_locked()
                if self._login_state == "login_required":
                    raise YtDataError("login_required")

        with self._api_lock:
            if use_public:
                client = self._get_public_client_locked()
            else:
                client = self._get_auth_client_locked()
                with self._state_lock:
                    need_check = (self._login_state == "unknown")
                if need_check:
                    self._verify_account_locked(client)
            try:
                raw = client.search(q, filter=kind, limit=30)
            except Exception as exc:
                err = classify_exception(exc)
                if err.code == "paused":
                    raise self._handle_rate_limit(err)
                if (not use_public
                        and err.code in ("login_required", "youtube_changed",
                                         "not_available")):
                    self._verify_account_locked(client)
                    if err.code == "login_required":
                        raise YtDataError("not_available")
                raise err
            return extract_search_results(raw, kind, cached_ids=cached_ids)

    def get_artist(self, artist_id, refresh=False, cached_ids=None):
        """Return artist id, name, up to 100 top tracks, and up to 100 albums.

        Uses the signed-out client, checks YouTube pause first, and caches
        for `ttl_seconds` (10 minutes). Makes up to 3 YouTube requests:
        get_artist, then optionally get_playlist for full top songs and
        get_artist_albums for all albums. Non-rate-limit failures on the
        2nd or 3rd request fall back to get_artist's inline results.
        Singles are left out because they come without a playlist id.
        """
        try:
            cid = ids.parse_channel_id(artist_id)
        except ids.ChannelIdError:
            raise YtDataError("bad_request", "Invalid artist ID.")
        if self._pause_check is not None:
            until_wall = self._pause_check()
            if until_wall is not None:
                raise YtDataError("paused", format_paused_message(until_wall))

        now = self._clock()
        with self._state_lock:
            cached_entry = self._artist_cache.get(cid)
            if (not refresh and cached_entry is not None
                    and (now - cached_entry[0]) < self.ttl_seconds):
                return _with_artist_cached_flags(cached_entry[1], cached_ids)

        with self._api_lock:
            if self._pause_check is not None:
                until_wall = self._pause_check()
                if until_wall is not None:
                    raise YtDataError(
                        "paused", format_paused_message(until_wall))
            client = self._get_public_client_locked()
            try:
                raw = client.get_artist(cid)
            except Exception as exc:
                err = classify_exception(exc, is_playlist=True)
                if err.code == "paused":
                    raise self._handle_rate_limit(err)
                raise err

            if not isinstance(raw, dict):
                raise YtDataError("youtube_changed")

            name = ids.clean_text(raw.get("name")) or cid
            used_fallback = False

            # Top songs (2nd request: one request via limit=1; fallback to inline 5)
            songs_sec = raw.get("songs")
            if not isinstance(songs_sec, dict):
                songs_sec = {}
            fallback_tracks = extract_artist_tracks(
                songs_sec.get("results"), cached_ids=cached_ids)
            tracks = fallback_tracks
            songs_pid = songs_sec.get("browseId")
            if isinstance(songs_pid, str) and ids.is_playlist_id(songs_pid):
                try:
                    raw_pl = client.get_playlist(
                        songs_pid, limit=ARTIST_SONGS_REQUEST_LIMIT)
                except Exception as exc:
                    err = classify_exception(exc, is_playlist=True)
                    if err.code == "paused":
                        raise self._handle_rate_limit(err)
                    raw_pl = None
                if (isinstance(raw_pl, dict)
                        and isinstance(raw_pl.get("tracks"), list)):
                    full_tracks = extract_artist_tracks(
                        raw_pl.get("tracks"), cached_ids=cached_ids)
                    if full_tracks:
                        tracks = full_tracks
                    elif fallback_tracks:
                        used_fallback = True
                else:
                    used_fallback = True

            # Albums (3rd request: all albums; fallback to inline 10; singles omitted)
            albums_sec = raw.get("albums")
            if not isinstance(albums_sec, dict):
                albums_sec = {}
            fallback_albums = extract_artist_albums(
                albums_sec.get("results"), artist_name=name)
            albums = fallback_albums
            albums_bid = albums_sec.get("browseId")
            albums_params = albums_sec.get("params")
            if (isinstance(albums_bid, str) and albums_bid.strip()
                    and isinstance(albums_params, str)
                    and albums_params.strip()):
                try:
                    raw_albums = client.get_artist_albums(
                        albums_bid, albums_params, limit=ARTIST_ALBUMS_LIMIT)
                except Exception as exc:
                    err = classify_exception(exc)
                    if err.code == "paused":
                        raise self._handle_rate_limit(err)
                    raw_albums = None
                if isinstance(raw_albums, list):
                    full_albums = extract_artist_albums(
                        raw_albums, artist_name=name)
                    if full_albums:
                        albums = full_albums
                    elif fallback_albums:
                        used_fallback = True
                else:
                    used_fallback = True

            artist_obj = {
                "id": cid,
                "name": name,
                "tracks": tracks,
                "albums": albums,
            }
            if not used_fallback:
                with self._state_lock:
                    self._artist_cache[cid] = (self._clock(), artist_obj)
            return _with_artist_cached_flags(artist_obj, cached_ids)

    def _consume_match_quota_locked(self):
        """Enforce 150 match lookups/hour separately from music playback."""
        now_mono = self._clock()
        cutoff = now_mono - 3600.0
        self._match_times = [t for t in self._match_times if t > cutoff]
        if len(self._match_times) >= MATCH_MAX_PER_HOUR:
            wait_s = max(1.0, (self._match_times[0] + 3600.0) - now_mono)
            until_ts = time.time() + wait_s
            try:
                hhmm = time.strftime("%H:%M", time.localtime(until_ts))
                msg = (
                    "Too many playlist song lookups in the last hour; paused until %s."
                    % hhmm
                )
            except (TypeError, ValueError, OSError):
                msg = "Too many playlist song lookups in the last hour; try again later."
            raise YtDataError("paused", msg)
        self._match_times.append(now_mono)

    def match_song(self, artist, title, cached_ids=None):
        """Look up one song via signed-out YouTube Music search (limit=5).

        Returns {'found': True, 'track': {...}} or {'found': False}.
        Cached for 1 hour (cache hits do not count toward the 150/hour limit).
        Reaching 150/hour stops only lookups; a real YouTube 429 triggers the
        shared global pause.
        """
        if not isinstance(artist, str) or ids.has_control_chars(artist):
            raise YtDataError("bad_request", "Invalid artist.")
        if not isinstance(title, str) or ids.has_control_chars(title):
            raise YtDataError("bad_request", "Invalid title.")
        clean_artist = artist.strip()
        clean_title = title.strip()
        if not clean_artist or len(clean_artist) > MATCH_MAX_ARTIST_CHARS:
            raise YtDataError("bad_request", "Invalid artist length.")
        if not clean_title or len(clean_title) > MATCH_MAX_TITLE_CHARS:
            raise YtDataError("bad_request", "Invalid title length.")

        cache_key = songmatch.normalize_cache_key(clean_artist, clean_title)
        now = self._clock()
        with self._state_lock:
            hit = self._match_cache.get(cache_key)
            if hit is not None and (now - hit[0]) < MATCH_CACHE_TTL_SECONDS:
                self._match_cache.move_to_end(cache_key)
                return _match_result_with_cached(hit[1], cached_ids)

        if self._pause_check is not None:
            until_wall = self._pause_check()
            if until_wall is not None:
                raise YtDataError("paused", format_paused_message(until_wall))

        with self._api_lock:
            now = self._clock()
            with self._state_lock:
                hit = self._match_cache.get(cache_key)
                if hit is not None and (now - hit[0]) < MATCH_CACHE_TTL_SECONDS:
                    self._match_cache.move_to_end(cache_key)
                    return _match_result_with_cached(hit[1], cached_ids)
            if self._pause_check is not None:
                until_wall = self._pause_check()
                if until_wall is not None:
                    raise YtDataError(
                        "paused", format_paused_message(until_wall))

            self._consume_match_quota_locked()
            client = self._get_public_client_locked()
            query = ("%s %s" % (clean_artist, clean_title))[:ids.MAX_SEARCH_LEN]
            try:
                raw = client.search(query, filter="songs", limit=5)
            except Exception as exc:
                err = classify_exception(exc)
                if err.code == "paused":
                    raise self._handle_rate_limit(err)
                raise err

            candidates = extract_search_results(
                raw, "songs", cached_ids=cached_ids)
            matched = songmatch.match_track(clean_artist, clean_title, candidates)
            stored = dict(matched) if matched is not None else None
            with self._state_lock:
                self._match_cache[cache_key] = (self._clock(), stored)
                self._match_cache.move_to_end(cache_key)
                while len(self._match_cache) > MATCH_CACHE_MAX_ENTRIES:
                    self._match_cache.popitem(last=False)
            return _match_result_with_cached(stored, cached_ids)

    def _select_read_client_locked(self):
        if self.allow_signed_out:
            return self._get_public_client_locked()
        return self._get_auth_client_locked()


def _with_cached_flags(playlist, cached_ids):
    """Return a shallow copy of playlist with fresh `cached` booleans."""
    tracks = []
    cset = cached_ids or ()
    for t in playlist["tracks"]:
        item = dict(t)
        item["cached"] = item["id"] in cset
        tracks.append(item)
    return {
        "id": playlist["id"],
        "title": playlist["title"],
        "tracks": tracks,
    }


def _with_artist_cached_flags(artist, cached_ids):
    """Return a shallow copy of artist with fresh `cached` booleans."""
    tracks = []
    cset = cached_ids or ()
    for t in artist["tracks"]:
        item = dict(t)
        item["cached"] = item["id"] in cset
        tracks.append(item)
    return {
        "id": artist["id"],
        "name": artist["name"],
        "tracks": tracks,
        "albums": [dict(a) for a in artist["albums"]],
    }


def _match_result_with_cached(track, cached_ids):
    if track is None:
        return {"found": False}
    item = dict(track)
    item["cached"] = bool(cached_ids and item["id"] in cached_ids)
    return {"found": True, "track": item}

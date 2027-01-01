#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Development server for offline fake YouTube and optional --real testing.

Offline fake server (default, runs without network or cookies):

    python3 tests/dev_server.py [--port 8085] [--fake-delay 0.4] [--dead-login]

Real YouTube mode (signed out, own data folder):

    /opt/g4music/venv/bin/python3 tests/dev_server.py --real \\
        --data-dir ~/g4dev/data --port 8082

Trigger video IDs:
    ERRloginreq  -> login_required   (401)
    ERRnotavail  -> not_available    (404)
    ERRpaused00  -> paused           (429)
    ERRoffline0  -> offline          (503)
    ERRytchange  -> youtube_changed  (502)
    ERRdiskfull  -> disk_full        (507)
    ERRinternal  -> internal         (500)
    (and bad_request (400) via any invalid ID / query / kind)
"""

import base64
import importlib.machinery
import importlib.util
import os
import shutil
import signal
import struct
import sys
import tempfile
import threading
import time

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(TESTS_DIR)
LIB_DIR = os.path.join(ROOT_DIR, "pi", "lib")
SERVER_SCRIPT = os.path.join(ROOT_DIR, "pi", "bin", "g4-server")
FETCH_SCRIPT = os.path.join(ROOT_DIR, "pi", "bin", "g4-fetch")

if LIB_DIR not in sys.path:
    sys.path.insert(0, LIB_DIR)

import cache as cache_mod  # noqa: E402
import config as config_mod  # noqa: E402
import fetchcmd  # noqa: E402
import fetchqueue  # noqa: E402
import ids  # noqa: E402
import layout  # noqa: E402
import librarysave  # noqa: E402
import playlists as playlists_mod  # noqa: E402
import songmatch  # noqa: E402
import videosearch  # noqa: E402
import videostream  # noqa: E402
import ytdata  # noqa: E402


def load_server_module():
    abs_path = os.path.abspath(SERVER_SCRIPT)
    loader = importlib.machinery.SourceFileLoader("g4_server_mod", abs_path)
    spec = importlib.util.spec_from_file_location(
        loader.name, abs_path, loader=loader)
    mod = importlib.util.module_from_spec(spec)
    mod.__file__ = abs_path
    loader.exec_module(mod)
    return mod


# Trigger video IDs -> (error_code, g4-fetch exit code)
TRIGGER_VIDEO_IDS = {
    "ERRloginreq": ("login_required", fetchcmd.EXIT_LOGIN_REQUIRED),
    "ERRnotavail": ("not_available", fetchcmd.EXIT_NOT_AVAILABLE),
    "ERRpaused00": ("paused", fetchcmd.EXIT_PAUSED),
    "ERRoffline0": ("offline", fetchcmd.EXIT_OFFLINE),
    "ERRytchange": ("youtube_changed", fetchcmd.EXIT_YOUTUBE_CHANGED),
    "ERRdiskfull": ("disk_full", fetchcmd.EXIT_DISK_FULL),
    "ERRinternal": ("internal", fetchcmd.EXIT_INTERNAL),
    "ERRvidlogin": ("not_available", fetchcmd.EXIT_VIDEO_NEEDS_LOGIN),
    "ERRvidlong0": ("not_available", fetchcmd.EXIT_VIDEO_TOO_LONG),
    "ERRvidlive0": ("not_available", fetchcmd.EXIT_VIDEO_LIVE),
}

TRIGGER_PLAYLIST_IDS = {
    "PL_login_required": "login_required",
    "PL_not_available": "not_available",
    "PL_paused": "paused",
    "PL_offline": "offline",
    "PL_youtube_changed": "youtube_changed",
    "PL_disk_full": "disk_full",
    "PL_internal": "internal",
}


def _minimal_mp4_bytes():
    """Tiny valid Fast-Start MP4 (ftyp + moov + mdat) for fake fetches."""
    def box(tag, payload):
        return struct.pack(">I", 8 + len(payload)) + tag.encode("latin-1") + payload
    return (box("ftyp", b"M4A isom")
            + box("moov", b"dev-fake-moov-atom")
            + box("mdat", b"dev-fake-audio-data" * 32))


# Real 32x24 JPEG (top half red, bottom half blue) for offline thumbnail & cover tests.
_MINIMAL_JPEG = base64.b64decode(
    "/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAA"
    "AAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAIKADAAQAAAABAAAAGAAAAAD/7QA4UGhvdG9z"
    "aG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/8AAEQgA"
    "GAAgAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIB"
    "AwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYX"
    "GBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeI"
    "iYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn"
    "6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIB"
    "AgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDTh"
    "JfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWG"
    "h4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm"
    "5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwQDAwMEBQQEBAQFBwUFBQUFBwgHBwcHBwcI"
    "CAgICAgICAoKCgoKCgsLCwsLDQ0NDQ0NDQ0NDf/bAEMBAgICAwMDBgMDBg0JBwkNDQ0NDQ0N"
    "DQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDf/dAAQAAv/aAAwD"
    "AQACEQMRAD8A+d6Kw/7a/wCmP/j3/wBaj+2v+mP/AI9/9avO/wCJe+P/APoA/wDKtH/5Yf3V"
    "/wATQ+GX/Qz/APKNf/5UblFYf9tf9Mf/AB7/AOtR/bX/AEx/8e/+tR/xL3x//wBAH/lWj/8A"
    "LA/4mh8Mv+hn/wCUa/8A8qP/0Pj+iiiv9JD+bwooooA//9k="
)


def _raw_fake_tracks():
    """Invented track catalogue, including edge cases for plist/HTML escaping."""
    tracks = [
        {
            "videoId": "DEVtrack001",
            "title": "Demo Signal One",
            "artists": [{"name": "Synth Ensemble"}],
            "album": {"name": "Test Tapes"},
            "duration_seconds": 657,
            "isAvailable": True,
            # Secret-looking fields that ytdata MUST strip:
            "feedbackTokens": {"add": "SECRET-FEEDBACK-TOKEN-1"},
        },
        {
            "videoId": "DEVtrack002",
            "title": "Echo Drift (Ümlaut & <Test>)",
            "artists": [{"name": "Kilo & Watt"}],
            "album": {"name": "Sample Sessions"},
            "duration_seconds": 750,
            "isAvailable": True,
            "feedbackTokens": {"add": "SECRET-FEEDBACK-TOKEN-2"},
        },
        {
            "videoId": "DEVtrack003",
            "title": "Analog Pulse",
            "artists": [{"name": "Field Recording"}],
            "album": {"name": "Benchmarks"},
            "duration_seconds": 317,
            "isAvailable": True,
        },
        {
            "videoId": "DEV140track",
            "title": "Official Video Only (128 kbps)",
            "artists": [{"name": "Demo Artist"}],
            "album": {"name": "Singles"},
            "duration_seconds": 215,
            "isAvailable": True,
        },
        {
            # Stress track: HTML tags, <, &, emoji, control chars,
            # lone surrogate, and missing album/duration/artist.
            "videoId": "DEVspecial1",
            "title": "<b>Alert</b> & <script>alert(1)</script> äöüß 🎵 \x00\x07\x1f\ud800",
            "artists": None,
            "album": None,
            "duration_seconds": None,
            "isAvailable": True,
        },
        {
            "videoId": "DEVunavail1",
            "title": "Unavailable Song",
            "artists": [{"name": "Missing"}],
            "duration_seconds": 180,
            "isAvailable": False,
        },
    ]
    return tracks


class _FakeWriteClient(object):
    """Offline fake ytmusicapi client for dev_server / app tests."""

    def __init__(self, data_svc):
        self._data = data_svc
        self.context = {"context": {"user": {}}}
        self.created_calls = []
        self.drop_one_on_readback = False

    def create_playlist(self, title, description, privacy_status="PRIVATE", video_ids=None):
        vids = list(video_ids or [])
        pid = "PLdevSaved%03d" % (len(self.created_calls) + 1)
        self.created_calls.append({
            "id": pid,
            "title": title,
            "description": description,
            "privacy_status": privacy_status,
            "video_ids": vids,
        })
        self._data._saved_playlists[pid] = {
            "id": pid,
            "title": title,
            "video_ids": vids,
        }
        return pid

    def get_playlist(self, pid, limit=200):
        saved = self._data._saved_playlists.get(pid)
        if saved is None:
            raise ytdata.YtDataError("not_available")
        vids = list(saved["video_ids"])
        if self.drop_one_on_readback and len(vids) > 1:
            vids = vids[:-1]
        return {
            "title": saved["title"],
            "tracks": [
                {"videoId": v, "title": "Saved " + v, "isAvailable": True}
                for v in vids
            ],
        }


class FakeDataService(object):
    """Offline imitation of ytdata.YtDataService for stage 1."""

    def __init__(self, dead_login=False):
        self._lock = threading.Lock()
        self._api_lock = threading.Lock()
        self._state_lock = threading.Lock()
        self._playlists_cache = None
        self.brand_account = ""
        self.allow_signed_out = False
        self._pause_check = None
        self.dead_login = bool(dead_login)
        self.account_name = "Demo User"
        self._tracks = _raw_fake_tracks()
        self._saved_playlists = {}
        self._write_client = _FakeWriteClient(self)
        self._long_tracks = [
            {
                "videoId": "DEVlong%04d" % i,
                "title": "Long List Track %03d" % i,
                "artists": [{"name": "Demo Band"}],
                "album": {"name": "Big Album"},
                "duration_seconds": 180 + (i % 120),
                "isAvailable": True,
            }
            for i in range(1, 126)
        ]

    def set_dead_login(self, dead):
        with self._lock:
            self.dead_login = bool(dead)

    def get_login_info(self):
        with self._lock:
            if self.dead_login:
                return "login_required", ""
            return "ok", self.account_name

    def is_login_blocked(self):
        with self._lock:
            return self.dead_login

    def mark_login_required(self):
        with self._lock:
            self.dead_login = True

    def check_login(self):
        with self._lock:
            if self.dead_login:
                raise ytdata.YtDataError("login_required")
            return self.account_name

    def _get_auth_client_locked(self):
        with self._lock:
            if self.dead_login:
                raise ytdata.YtDataError("login_required")
        return self._write_client

    def _verify_account_locked(self, client):
        del client
        return self.check_login()

    def _handle_rate_limit(self, err):
        return err

    def get_playlists(self, refresh=False):
        with self._lock:
            if self.dead_login:
                raise ytdata.YtDataError("login_required")
        raw = [
            {"playlistId": "PLdev001", "title": "Electronic & <Classics> äöü", "count": "6"},
            {"playlistId": "LM", "title": "Liked Music", "count": 3},
            {"playlistId": "PLdevLong1", "title": "Long Playlist (125)", "count": 125},
        ]
        for pid, saved in self._saved_playlists.items():
            raw.append({
                "playlistId": pid,
                "title": saved["title"],
                "count": len(saved["video_ids"]),
            })
        # Pass through real extract_playlists so LM-first and cleaning are exercised.
        return ytdata.extract_playlists(raw)

    def get_playlist(self, playlist_id, refresh=False, cached_ids=None):
        pid = ids.parse_playlist_id(playlist_id)
        if pid in TRIGGER_PLAYLIST_IDS:
            raise ytdata.YtDataError(TRIGGER_PLAYLIST_IDS[pid])
        with self._lock:
            if self.dead_login:
                raise ytdata.YtDataError("login_required")
        if pid == "LM":
            raw = {"title": "Liked Music", "tracks": self._tracks[:3]}
        elif pid == "PLdev001":
            raw = {"title": "Electronic & <Classics> äöü", "tracks": self._tracks}
        elif pid == "PLdevLong1":
            raw = {"title": "Long Playlist (125)", "tracks": self._long_tracks}
        elif pid == "OLAK5uy_dev_album1":
            raw = {"title": "Test Tapes (Album)", "tracks": self._tracks[:2]}
        elif pid == "OLAK5uy_dev_album2":
            raw = {"title": "L'Estro Armonico", "tracks": [self._tracks[2], self._tracks[0]]}
        elif pid in self._saved_playlists:
            saved = self._saved_playlists[pid]
            raw = {
                "title": saved["title"],
                "tracks": [
                    {"videoId": v, "title": "Saved " + v, "isAvailable": True}
                    for v in saved["video_ids"]
                ],
            }
        else:
            raise ytdata.YtDataError("not_available")
        return ytdata.extract_playlist(raw, pid, cached_ids=cached_ids)

    def get_cached_playlist(self, playlist_id):
        try:
            return self.get_playlist(playlist_id)
        except Exception:
            return None

    def _raw_artists(self):
        return [
            {
                "browseId": "UCdevVivaldi000000000001",
                "artist": "Antonio Vivaldi",
                "thumbnails": [{"url": "https://lh3.googleusercontent.com/secret"}],
            },
            {
                "browseId": "UCdevSynthEns00000000002",
                "artist": "Synth Ensemble",
            },
            {
                "browseId": "UCdevEmptyArt00000000003",
                "artist": "Quiet Artist",
            },
        ]

    def get_artist(self, artist_id, refresh=False, cached_ids=None):
        try:
            cid = ids.parse_channel_id(artist_id)
        except ids.ChannelIdError:
            raise ytdata.YtDataError("bad_request", "Invalid artist ID.")
        if cid == "UCdevPaused0000000000001":
            raise ytdata.YtDataError("paused")
        if cid == "UCdevVivaldi000000000001":
            name = "Antonio Vivaldi"
            raw_tracks = [
                {
                    "videoId": "DEVtrack001",
                    "title": "Spring",
                    "artists": [{"name": "Antonio Vivaldi"}],
                    "album": {"name": "The Four Seasons"},
                    "duration_seconds": 324,
                    "isAvailable": True,
                },
                {
                    "videoId": "DEVtrack002",
                    "title": "Summer",
                    "artists": [{"name": "Antonio Vivaldi"}],
                    "album": {"name": "The Four Seasons"},
                    "duration_seconds": 404,
                    "isAvailable": True,
                },
                {
                    "videoId": "DEVtrack003",
                    "title": "Winter",
                    "artists": [{"name": "Antonio Vivaldi"}],
                    "album": {"name": "L'Estro Armonico"},
                    "duration_seconds": 120,
                    "isAvailable": True,
                },
            ]
            raw_albums = [
                {
                    "playlistId": "OLAK5uy_dev_album1",
                    "title": "The Four Seasons",
                    "year": "1725",
                },
                {
                    "playlistId": "OLAK5uy_dev_album2",
                    "title": "L'Estro Armonico",
                    "year": "1711",
                },
            ]
            return {
                "id": cid,
                "name": name,
                "tracks": ytdata.extract_artist_tracks(raw_tracks, cached_ids=cached_ids),
                "albums": ytdata.extract_artist_albums(raw_albums, artist_name=name),
            }
        if cid == "UCdevSynthEns00000000002":
            name = "Synth Ensemble"
            raw_albums = [
                {
                    "audioPlaylistId": "OLAK5uy_dev_album1",
                    "title": "Test Tapes (Album)",
                    "year": "2023",
                },
            ]
            return {
                "id": cid,
                "name": name,
                "tracks": ytdata.extract_artist_tracks(self._tracks[:2], cached_ids=cached_ids),
                "albums": ytdata.extract_artist_albums(raw_albums, artist_name=name),
            }
        if cid == "UCdevEmptyArt00000000003":
            return {
                "id": cid,
                "name": "Quiet Artist",
                "tracks": [],
                "albums": [],
            }
        raise ytdata.YtDataError("not_available")

    def _raw_match_catalogue(self):
        return [
            {
                "videoId": "MCHclas0001",
                "title": "Spring",
                "artists": [{"name": "Antonio Vivaldi Orchestra"}],
                "album": {"name": "The Four Seasons"},
                "duration_seconds": 324,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0002",
                "title": "Summer",
                "artists": [{"name": "Antonio Vivaldi Orchestra"}],
                "album": {"name": "The Four Seasons"},
                "duration_seconds": 404,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0003",
                "title": "Brandenburg Concerto No. 3",
                "artists": [{"name": "Johann Sebastian Bach"}],
                "album": {"name": "Brandenburg Concertos"},
                "duration_seconds": 190,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0004",
                "title": "Moonlight Sonata",
                "artists": [{"name": "Ludwig van Beethoven"}],
                "album": {"name": "Piano Sonatas"},
                "duration_seconds": 562,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0005",
                "title": "Nocturne Op. 9 No. 2",
                "artists": [{"name": "Frederic Chopin Trio"}],
                "album": {"name": "Nocturnes"},
                "duration_seconds": 420,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0006",
                "title": "Eine kleine Nachtmusik",
                "artists": [{"name": "Wolfgang Amadeus Mozart"}],
                "album": {"name": "Serenades"},
                "duration_seconds": 660,
                "isAvailable": True,
            },
            {
                "videoId": "MCHclas0007",
                "title": "Gymnopedie No. 1",
                "artists": [{"name": "Erik Satie"}],
                "album": {"name": "Trois Gymnopedies"},
                "duration_seconds": 140,
                "isAvailable": True,
            },
            {
                "videoId": "MCHlong0001",
                "title": "Long Suite",
                "artists": [{"name": "Chamber Ensemble"}],
                "album": {"name": "Extended"},
                "duration_seconds": 720,
                "isAvailable": True,
            },
            {
                "videoId": "MCHfill0001",
                "title": "Five Minute Tune",
                "artists": [{"name": "Demo Artist"}],
                "album": {"name": "Demo Album"},
                "duration_seconds": 300,
                "isAvailable": True,
            },
            {
                "videoId": "MCHfill0002",
                "title": "Five Minute Tune Two",
                "artists": [{"name": "Demo Artist"}],
                "album": {"name": "Demo Album"},
                "duration_seconds": 300,
                "isAvailable": True,
            },
            {
                "videoId": "MCHfill0003",
                "title": "Four Minute Tune",
                "artists": [{"name": "Demo Artist"}],
                "album": {"name": "Demo Album"},
                "duration_seconds": 240,
                "isAvailable": True,
            },
        ]

    def match_song(self, artist, title, cached_ids=None):
        if not isinstance(artist, str) or ids.has_control_chars(artist):
            raise ytdata.YtDataError("bad_request", "Invalid artist.")
        if not isinstance(title, str) or ids.has_control_chars(title):
            raise ytdata.YtDataError("bad_request", "Invalid title.")
        clean_artist = artist.strip()
        clean_title = title.strip()
        if not clean_artist or len(clean_artist) > ytdata.MATCH_MAX_ARTIST_CHARS:
            raise ytdata.YtDataError("bad_request", "Invalid artist length.")
        if not clean_title or len(clean_title) > ytdata.MATCH_MAX_TITLE_CHARS:
            raise ytdata.YtDataError("bad_request", "Invalid title length.")
        if clean_title.startswith("trigger:"):
            code = clean_title.split(":", 1)[1].strip()
            if code in ytdata.ERROR_HTTP_STATUS:
                raise ytdata.YtDataError(code)
        candidates = [
            ytdata.extract_track(item, cached_ids=cached_ids)
            for item in self._raw_match_catalogue() + self._tracks
        ]
        candidates = [c for c in candidates if c is not None]
        matched = songmatch.match_track(clean_artist, clean_title, candidates)
        if matched is None:
            return {"found": False}
        return {"found": True, "track": matched}

    def search(self, query, kind="songs", cached_ids=None):
        q = ids.validate_search_query(query)
        if kind not in ytdata.VALID_SEARCH_KINDS:
            raise ytdata.YtDataError("bad_request", "Invalid search kind.")
        if q.startswith("trigger:"):
            code = q.split(":", 1)[1].strip()
            if code in ytdata.ERROR_HTTP_STATUS:
                raise ytdata.YtDataError(code)
        if kind == "artists":
            ql = q.lower()
            raw_artists = self._raw_artists()
            matches = [a for a in raw_artists if ql in a["artist"].lower()]
            if not matches:
                matches = raw_artists
            return ytdata.extract_search_results(matches, "artists", cached_ids=cached_ids)
        with self._lock:
            if self.dead_login:
                raise ytdata.YtDataError("login_required")
        if kind == "albums":
            raw = [
                {
                    "playlistId": "OLAK5uy_dev_album1",
                    "title": "Test Tapes (Album) & <Demo>",
                    "artists": [{"name": "Synth Ensemble"}],
                    "year": "2023",
                },
            ]
            return ytdata.extract_search_results(raw, "albums", cached_ids=cached_ids)
        ql = q.lower()
        matches = [
            t for t in self._tracks
            if ql in (t.get("title") or "").lower()
            or any(ql in (a.get("name") or "").lower()
                   for a in (t.get("artists") or []) if isinstance(a, dict))
        ]
        if not matches:
            matches = self._tracks[:3]
        return ytdata.extract_search_results(matches, kind, cached_ids=cached_ids)


class FakeFetchHandle(object):
    """Simulates a background fetch process for stage 1."""

    def __init__(self, video_id, cache_mgr, delay, tracks_by_id):
        self.video_id = video_id
        self.cache = cache_mgr
        self.delay = float(delay)
        self.tracks_by_id = tracks_by_id
        self.returncode = None
        self._done = threading.Event()
        self._cancelled = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def _run(self):
        # Trigger IDs fail immediately (or after a short beat).
        if self.video_id in TRIGGER_VIDEO_IDS:
            if self._cancelled.wait(timeout=min(0.05, self.delay)):
                self.returncode = fetchcmd.EXIT_TERMINATED
            else:
                self.returncode = TRIGGER_VIDEO_IDS[self.video_id][1]
            self._done.set()
            return

        if self._cancelled.wait(timeout=self.delay):
            self.returncode = fetchcmd.EXIT_TERMINATED
            self._done.set()
            return

        # Write companion files BEFORE .m4a (matches g4-fetch publish order).
        os.makedirs(self.cache.media_dir, exist_ok=True)
        mp4 = _minimal_mp4_bytes()

        raw = self.tracks_by_id.get(self.video_id) or {}
        title = ids.clean_text(raw.get("title")) or self.video_id
        artists = [
            ids.clean_text(a.get("name"))
            for a in (raw.get("artists") or [])
            if isinstance(a, dict) and a.get("name")
        ]
        artist = ", ".join(a for a in artists if a)
        album = (ids.clean_text((raw.get("album") or {}).get("name"))
                 if isinstance(raw.get("album"), dict) else "")
        dur = raw.get("duration_seconds") or 180
        itag = "140" if self.video_id == "DEV140track" else "141"
        kbps = 128 if itag == "140" else 256

        playlists_mod.write_pair(
            self.cache.media_dir,
            self.video_id,
            "/media/%s.m4a" % self.video_id,
            title,
            dur,
        )
        jpg_path = self.cache.jpg_path(self.video_id)
        with open(jpg_path, "wb") as f:
            f.write(_MINIMAL_JPEG)
        os.chmod(jpg_path, 0o644)
        self.cache.write_meta(self.video_id, {
            "id": self.video_id,
            "title": title,
            "artist": artist,
            "album": album,
            "duration": dur,
            "itag": itag,
            "kbps": kbps,
            "size": len(mp4),
        })
        m4a_path = self.cache.m4a_path(self.video_id)
        with open(m4a_path, "wb") as f:
            f.write(mp4)
        os.chmod(m4a_path, 0o644)

        self.returncode = fetchcmd.EXIT_OK
        self._done.set()

    def poll(self):
        return self.returncode

    def terminate(self):
        self._cancelled.set()

    def kill(self):
        self._cancelled.set()

    def wait(self, timeout=None):
        self._done.wait(timeout=timeout)
        return self.returncode


class FakeFetchRunner(object):
    def __init__(self, cache_mgr, delay=0.4):
        self.cache = cache_mgr
        self.delay = float(delay)
        self._tracks_by_id = {t["videoId"]: t for t in _raw_fake_tracks()}

    def start(self, video_id):
        return FakeFetchHandle(
            video_id, self.cache, self.delay, self._tracks_by_id)


def _raw_fake_videos():
    """Invented YouTube video search entries for offline tests."""
    now = int(time.time())
    return [
        {
            "id": "VIDdemo0001",
            "title": "Big Buck Bunny 240p Demo",
            "channel": "Blender Foundation",
            "channel_id": "UCdemoBlender00000000001",
            "duration": 635,
            "view_count": 1234567,
            "timestamp": now - 5 * 86400,
            "live_status": "not_live",
            # Secret-looking field that videosearch MUST drop:
            "url": "https://rr1---sn-secret.googlevideo.com/videoplayback?sig=LEAK",
        },
        {
            "id": "VIDdemo0002",
            "title": "Retro Mac G4 Repair — Ümlauts & <Clips> 🎬",
            "channel": "Mac & Craft",
            "channel_id": "UCdemoMacCraft0000000002",
            "duration": 1420,
            "view_count": 48200,
            "timestamp": now - 14 * 86400,
            "live_status": "not_live",
        },
        {
            "id": "VIDdemo0003",
            "title": "Short Clip (360p fallback)",
            "channel": "Archive Channel",
            "channel_id": "UCdemoArchive00000000003",
            "duration": 95,
            "view_count": 900,
            "timestamp": now - 90 * 86400,
            "live_status": "not_live",
        },
        {
            # Must be filtered out by extract_video_search_results (live stream):
            "id": "VIDlive9999",
            "title": "24/7 Live Radio",
            "channel": "Live Channel",
            "duration": None,
            "is_live": True,
            "live_status": "is_live",
        },
        {
            # Must be filtered out (no duration):
            "id": "VIDnodur999",
            "title": "Upcoming Premiere",
            "channel": "Premiere Channel",
            "duration": None,
            "live_status": "is_upcoming",
        },
    ]


def _raw_fake_channels():
    return [
        {
            "id": "UCdemoComputerphile00001",
            "title": "Computerphile",
            "channel_follower_count": 2540000,
            "thumbnails": [{"url": "https://yt3.googleusercontent.com/demo-cp", "width": 88}],
        },
        {
            "id": "UCdemoBlender00000000001",
            "title": "Blender Foundation",
            "channel_follower_count": 612000,
            "thumbnails": [{"url": "https://yt3.ggpht.com/demo-blender", "width": 88}],
        },
        {
            "id": "UCdemoMacCraft0000000002",
            "title": "Mac & Craft",
            "channel_follower_count": 48300,
            "thumbnails": [{"url": "https://yt3.googleusercontent.com/demo-mac", "width": 88}],
        },
        {
            "id": "UCdemoArchive00000000003",
            "title": "Archive Channel",
            # Deliberately omit subscribers to exercise optional field.
        },
        {
            "id": "UCdemoEmptyChan000000001",
            "title": "Empty Channel",
            "channel_follower_count": 12,
        },
    ]


def _raw_fake_computerphile_videos():
    now = int(time.time())
    items = [
        {
            "id": "VIDcp000001",
            "title": "Bank Encryption is Not Broken! A Very Long Technical Title That Must Truncate With Ellipsis",
            "channel": None,
            "channel_id": None,
            "duration": 671,
            "view_count": 1400000,
            "timestamp": now - 5 * 86400,
            "live_status": "not_live",
        },
        {
            "id": "VIDcp000002",
            "title": "Generative AI's Hidden Trap",
            "channel": None,
            "channel_id": None,
            "duration": 743,
            "view_count": 621000,
            "timestamp": now - 12 * 86400,
            "live_status": "not_live",
        },
        {
            "id": "VIDcp000003",
            "title": "SHA2 Fatal Flaw? (4 Hour Marathon)",
            "channel": None,
            "channel_id": None,
            "duration": 14400,  # > 3 hours -> playable: False
            "view_count": 132000,
            "timestamp": now - 35 * 86400,
            "live_status": "not_live",
        },
    ]
    for i in range(4, 36):
        items.append({
            "id": "VIDcp%06d" % i,
            "title": "Computerphile Episode %02d" % i,
            "channel": None,
            "channel_id": None,
            "duration": 500 + i * 17,
            "view_count": 50000 + i * 1111,
            "timestamp": now - (30 + i * 3) * 86400,
            "live_status": "not_live",
        })
    return items


class FakeVideoSearchService(object):
    """Offline imitation of videosearch.VideoSearchService for stage 1."""

    def __init__(self):
        self._entries = _raw_fake_videos()
        self._channels = _raw_fake_channels()
        self._cp_videos = _raw_fake_computerphile_videos()
        self._known_thumb_ids = set(
            [e["id"] for e in self._entries if ids.is_video_id(e.get("id"))]
            + [e["id"] for e in self._cp_videos]
            + [c["id"] for c in self._channels]
            + ["VIDpage%04d" % i for i in range(1, 50)]
        )

    def search(self, query):
        return self.search_videos(query, page=1)["videos"]

    def search_videos(self, query, page=1):
        q = ids.validate_search_query(query)
        p = int(page)
        if p < 1 or p > videosearch.MAX_SEARCH_PAGES:
            raise ytdata.YtDataError("bad_request", "Invalid page parameter.")
        if q.startswith("trigger:"):
            code = q.split(":", 1)[1].strip()
            if code in ytdata.ERROR_HTTP_STATUS:
                raise ytdata.YtDataError(code)
        ql = q.lower()
        if ql == "paged_videos":
            now = int(time.time())
            if p == 1:
                raw = [
                    {
                        "id": "VIDpage%04d" % i,
                        "title": "Paged Video %02d" % i,
                        "channel": "Paged Channel",
                        "channel_id": "UCdemoComputerphile00001",
                        "duration": 300 + i * 5,
                        "view_count": 1000 * i,
                        "timestamp": now - i * 86400,
                    }
                    for i in range(1, 21)
                ]
                vids = videosearch.extract_video_search_results({"entries": raw})
                return {"videos": vids, "more": True, "page": p}
            if p == 2:
                # Include one repeat (VIDpage0001) to test app-level dedup too.
                raw = [
                    {
                        "id": "VIDpage0001",
                        "title": "Paged Video 01 (repeat)",
                        "channel": "Paged Channel",
                        "channel_id": "UCdemoComputerphile00001",
                        "duration": 305,
                        "view_count": 1000,
                        "timestamp": now - 86400,
                    }
                ] + [
                    {
                        "id": "VIDpage%04d" % i,
                        "title": "Paged Video %02d" % i,
                        "channel": "Paged Channel",
                        "channel_id": "UCdemoComputerphile00001",
                        "duration": 300 + i * 5,
                        "view_count": 1000 * i,
                        "timestamp": now - i * 86400,
                    }
                    for i in range(21, 26)
                ]
                vids = videosearch.extract_video_search_results({"entries": raw})
                return {"videos": vids, "more": False, "page": p}
            return {"videos": [], "more": False, "page": p}

        if ql == "long_video":
            now = int(time.time())
            raw = [
                {
                    "id": "VIDtoolong1",
                    "title": "Four Hour Symposium",
                    "channel": "Archive Channel",
                    "channel_id": "UCdemoArchive00000000003",
                    "duration": 14400,
                    "view_count": 5000,
                    "timestamp": now - 10 * 86400,
                },
                self._entries[0],
            ]
            vids = videosearch.extract_video_search_results({"entries": raw})
            return {"videos": vids, "more": False, "page": p}

        if p > 1:
            return {"videos": [], "more": False, "page": p}
        matches = [
            e for e in self._entries
            if ql in (e.get("title") or "").lower()
            or ql in (e.get("channel") or "").lower()
        ]
        raw_entries = matches if matches else self._entries
        vids = videosearch.extract_video_search_results({"entries": raw_entries})
        return {"videos": vids, "more": False, "page": p}

    def search_channels(self, query, page=1):
        q = ids.validate_search_query(query)
        p = int(page)
        if p < 1 or p > videosearch.MAX_SEARCH_PAGES:
            raise ytdata.YtDataError("bad_request", "Invalid page parameter.")
        if q.startswith("trigger:"):
            code = q.split(":", 1)[1].strip()
            if code in ytdata.ERROR_HTTP_STATUS:
                raise ytdata.YtDataError(code)
        ql = q.lower()
        if p > 1:
            return {"channels": [], "more": False, "page": p}
        matches = [
            c for c in self._channels
            if ql in (c.get("title") or "").lower()
        ]
        raw_entries = matches if matches else self._channels
        chans, _, _ = videosearch.extract_channel_search_results(
            {"entries": raw_entries}
        )
        return {"channels": chans, "more": False, "page": p}

    def get_channel_videos(self, channel_id, page=1):
        try:
            cid = ids.parse_channel_id(channel_id)
        except ids.ChannelIdError:
            raise ytdata.YtDataError("bad_request", "Invalid channel ID.")
        p = int(page)
        if p < 1 or p > videosearch.MAX_CHANNEL_PAGES:
            raise ytdata.YtDataError("bad_request", "Invalid page parameter.")

        if cid == "UCdemoEmptyChan000000001":
            raise ytdata.YtDataError(
                "not_available", fetchcmd.CHANNEL_NO_VIDEOS_MESSAGE
            )
        if cid == "UCdemoComputerphile00001":
            start = (p - 1) * 30
            chunk = self._cp_videos[start:start + 30]
            vids = videosearch.extract_video_search_results(
                {"entries": chunk},
                default_channel="Computerphile",
                default_channel_id=cid,
            )
            more = (len(chunk) >= 30) and (p < videosearch.MAX_CHANNEL_PAGES)
            return {
                "id": cid,
                "title": "Computerphile",
                "videos": vids,
                "more": more,
                "page": p,
            }

        chan = next((c for c in self._channels if c["id"] == cid), None)
        if chan is None:
            raise ytdata.YtDataError("not_available")
        if p > 1:
            return {
                "id": cid,
                "title": chan["title"],
                "videos": [],
                "more": False,
                "page": p,
            }
        raw = [e for e in self._entries if e.get("channel_id") == cid]
        vids = videosearch.extract_video_search_results(
            {"entries": raw},
            default_channel=chan["title"],
            default_channel_id=cid,
        )
        return {
            "id": cid,
            "title": chan["title"],
            "videos": vids,
            "more": False,
            "page": p,
        }

    def fetch_thumbs(self, id_list):
        out = {}
        for item_id in id_list:
            if item_id in self._known_thumb_ids:
                out[item_id] = _MINIMAL_JPEG
        return out


class _FakeStreamHandle(object):
    """Tiny in-memory FLV byte stream for stage 1 offline tests."""

    def __init__(self):
        self._closed = threading.Event()
        # Minimal valid FLV header (9 bytes + PreviousTagSize0 = 13 bytes)
        self._payload = b"FLV\x01\x05\x00\x00\x00\x09\x00\x00\x00\x00" + (b"\x00" * 4096)

    def stop(self):
        self._closed.set()


class FakeVideoStreamService(object):
    """Offline imitation of videostream.VideoStreamService for stage 1."""

    def __init__(self):
        all_vids = _raw_fake_videos() + _raw_fake_computerphile_videos()
        self._videos_by_id = {v["id"]: v for v in all_vids}
        self._lock = threading.Lock()
        self._tokens = {}
        self._active = None
        self.write_timeout_seconds = 1200

    def paused_until_wall(self):
        return None

    def trigger_pause(self):
        pass

    def prepare_stream(self, video_id, start=0.0, quality=videostream.DEFAULT_QUALITY):
        if not ids.is_video_id(video_id):
            raise ytdata.YtDataError("bad_request", "Invalid video ID.")
        start_s = videostream.parse_start_seconds(start)
        qual = videostream.parse_quality(quality)

        if video_id in TRIGGER_VIDEO_IDS:
            code, exit_code = TRIGGER_VIDEO_IDS[video_id]
            custom_msg = fetchcmd.EXIT_TO_MESSAGE.get(exit_code)
            if code == "paused":
                msg = ytdata.format_paused_message(time.time() + 3600)
            else:
                msg = ytdata.error_message(code, custom_msg)
            raise ytdata.YtDataError(code, msg)

        raw = self._videos_by_id.get(video_id) or {}
        title = ids.clean_text(raw.get("title")) or video_id
        duration = int(raw.get("duration") or 120)
        if qual == "360":
            width, height, itag = 640, 360, "134+140"
        else:
            width, height, itag = 426, 240, "133+140"

        # Quantize real start to 5-second keyframe boundaries (like real sidx).
        real_start = float(int(start_s // 5.0) * 5)
        if real_start < 0.0:
            real_start = 0.0
        import secrets
        token = secrets.token_hex(16)
        with self._lock:
            self._tokens.clear()
            self._tokens[token] = {"id": video_id, "start": real_start}
            if self._active is not None:
                self._active.stop()
                self._active = None
        return {
            "ok": True,
            "url": "/stream/%s.flv" % token,
            "start": real_start,
            "duration": duration,
            "width": width,
            "height": height,
            "itag": itag,
            "title": title,
        }

    def open_stream(self, token):
        import io
        with self._lock:
            if token not in self._tokens:
                return None, None
            if self._active is not None:
                self._active.stop()
            h = _FakeStreamHandle()
            self._active = h
        return h, io.BytesIO(h._payload)

    def release_stream(self, stream):
        with self._lock:
            if self._active is stream:
                self._active = None
        stream.stop()

    def stop(self):
        with self._lock:
            if self._active is not None:
                self._active.stop()
                self._active = None
            self._tokens.clear()


class Stage1FetchQueue(fetchqueue.FetchQueue):
    """FetchQueue with non-latching trigger IDs for offline testing."""

    def _trigger_state(self, video_id):
        if video_id not in TRIGGER_VIDEO_IDS:
            return None
        code, exit_code = TRIGGER_VIDEO_IDS[video_id]
        custom_msg = fetchcmd.EXIT_TO_MESSAGE.get(exit_code)
        if code == "paused":
            msg = ytdata.format_paused_message(time.time() + 3600)
        else:
            msg = ytdata.error_message(code, custom_msg)
        return {
            "id": video_id,
            "state": "error",
            "error": {"code": code, "message": msg},
        }

    def prepare(self, primary_id, next_ids=(), retry=False):
        if primary_id in TRIGGER_VIDEO_IDS:
            all_ids = [primary_id] + list(next_ids)
            out = []
            for vid in all_ids:
                trig = self._trigger_state(vid)
                out.append(trig if trig is not None
                           else self.get_track_state(vid))
            return out
        return super(Stage1FetchQueue, self).prepare(
            primary_id, next_ids, retry=retry)

    def get_track_state(self, video_id):
        trig = self._trigger_state(video_id)
        if trig is not None:
            return trig
        return super(Stage1FetchQueue, self).get_track_state(video_id)


def build_stage1_app(data_dir, fake_delay=0.2, dead_login=False,
                     debounce_seconds=0.1, log_fn=None):
    """Build a stage 1 (offline fake) G4App for manual or unit testing."""
    server_mod = load_server_module()
    media_dir = os.path.join(data_dir, "media")
    os.makedirs(media_dir, exist_ok=True)
    cfg = config_mod.ServerConfig(
        brand_account="dev",
        cache_limit_mb=50,
        min_free_mb=0,
        prefetch=2,
        debounce_seconds=debounce_seconds,
    )
    cache_mgr = cache_mod.CacheManager(
        media_dir=media_dir,
        limit_bytes=cfg.cache_limit_bytes,
        min_free_bytes=0,
        free_bytes_fn=lambda: 1024 * 1024 * 1024,
    )
    data_svc = FakeDataService(dead_login=dead_login)
    runner = FakeFetchRunner(cache_mgr, delay=fake_delay)
    queue = Stage1FetchQueue(
        cache=cache_mgr,
        config=cfg,
        runner=runner,
        login_checker=data_svc.check_login,
        is_login_blocked=data_svc.is_login_blocked,
        mark_login_required=data_svc.mark_login_required,
        allow_signed_out=False,
        on_log=log_fn,
    )
    video_search = FakeVideoSearchService()
    video_stream = FakeVideoStreamService()
    lib_save = librarysave.LibrarySaveService(
        data_service=data_svc,
        state_path=os.path.join(data_dir, "library-save-state.json"),
        enabled=bool(cfg.playlist_save),
        log_fn=log_fn,
    )
    return server_mod.G4App(
        cfg, data_svc, cache_mgr, queue,
        versions={"yt_dlp": "dev-fake", "ytmusicapi": "dev-fake"},
        serve_media=True,
        log_fn=log_fn,
        video_search=video_search,
        video_stream=video_stream,
        library_save=lib_save,
    )


def build_stage2_app(data_dir, cookie_path=None):
    """Build a stage 2 (--real, signed-out) G4App on the Pi."""
    server_mod = load_server_module()
    os.makedirs(os.path.join(data_dir, "media"), exist_ok=True)
    os.makedirs(os.path.join(data_dir, "work"), exist_ok=True)
    os.makedirs(os.path.join(data_dir, "cache"), exist_ok=True)
    os.makedirs(os.path.join(data_dir, "secrets"), exist_ok=True)

    cpath = cookie_path or os.path.join(data_dir, "secrets", "cookies.txt")
    cfg = config_mod.ServerConfig(
        brand_account="",
        cache_limit_mb=500,
        min_free_mb=700,
        prefetch=2,
    )
    cache_mgr = cache_mod.CacheManager(
        media_dir=os.path.join(data_dir, "media"),
        limit_bytes=cfg.cache_limit_bytes,
        min_free_bytes=cfg.min_free_bytes,
    )
    data_svc = ytdata.YtDataService(
        cookie_path=cpath,
        brand_account="",
        ttl_seconds=cfg.metadata_ttl_seconds,
        allow_signed_out=True,
    )
    env = dict(os.environ)
    env["G4MUSIC_VAR"] = data_dir
    runner = fetchqueue.SubprocessFetchRunner(
        fetch_bin=FETCH_SCRIPT,
        allow_signed_out=True,
        wait_lock=True,
        env=env,
    )
    queue = fetchqueue.FetchQueue(
        cache=cache_mgr,
        config=cfg,
        runner=runner,
        login_checker=data_svc.check_login,
        is_login_blocked=data_svc.is_login_blocked,
        mark_login_required=data_svc.mark_login_required,
        cookie_token_fn=data_svc._current_token,
        allow_signed_out=True,
    )
    video_search = videosearch.VideoSearchService(
        timeout_seconds=cfg.video_search_timeout_seconds,
        ttl_seconds=cfg.video_search_ttl_seconds,
    )
    video_stream = videostream.VideoStreamService(
        config=cfg,
        state_path=os.path.join(data_dir, "work", "stream-state.json"),
        lock_path=os.path.join(data_dir, "work", "fetch.lock"),
    )
    return server_mod.G4App(
        cfg, data_svc, cache_mgr, queue,
        serve_media=True,
        video_search=video_search,
        video_stream=video_stream,
    )


def main(argv):
    args = argv[1:]
    real_mode = False
    dead_login = False
    host = "127.0.0.1"
    port = None
    data_dir = None
    cookie_path = None
    fake_delay = 0.4

    i = 0
    while i < len(args):
        a = args[i]
        if a == "--real":
            real_mode = True
            i += 1
        elif a == "--dead-login":
            dead_login = True
            i += 1
        elif a == "--host" and i + 1 < len(args):
            host = args[i + 1]
            i += 2
        elif a == "--port" and i + 1 < len(args):
            port = int(args[i + 1])
            i += 2
        elif a == "--data-dir" and i + 1 < len(args):
            data_dir = os.path.expanduser(args[i + 1])
            i += 2
        elif a == "--cookies" and i + 1 < len(args):
            cookie_path = os.path.expanduser(args[i + 1])
            i += 2
        elif a == "--fake-delay" and i + 1 < len(args):
            fake_delay = float(args[i + 1])
            i += 2
        else:
            print(
                "usage: dev_server.py [--real] [--dead-login] [--host HOST] "
                "[--port PORT] [--data-dir DIR] [--cookies FILE] "
                "[--fake-delay SEC]",
                file=sys.stderr,
            )
            return 2

    if port is None:
        port = 8082 if real_mode else 8085

    cleanup_tmp = False
    if data_dir is None:
        if real_mode:
            data_dir = os.path.expanduser("~/g4dev/data")
        else:
            data_dir = tempfile.mkdtemp(prefix="g4-dev-")
            cleanup_tmp = True

    server_mod = load_server_module()
    if real_mode:
        app = build_stage2_app(data_dir, cookie_path=cookie_path)
    else:
        app = build_stage1_app(data_dir, fake_delay=fake_delay,
                               dead_login=dead_login)

    httpd = server_mod.make_server(app, host=host, port=port)
    app.queue.start()

    def _stop(signum, frame):
        raise KeyboardInterrupt()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    print("dev_server (%s) listening on http://%s:%d/  (data=%s)"
          % ("stage 2 real" if real_mode else "stage 1 fake",
             host, port, data_dir), flush=True)
    if not real_mode:
        print("trigger video IDs:", ", ".join(
            "%s=%s" % (k, v[0]) for k, v in sorted(TRIGGER_VIDEO_IDS.items())),
            flush=True)
    try:
        httpd.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        print("\ndev_server stopping", flush=True)
    finally:
        httpd.server_close()
        app.queue.stop()
        if app.video_stream is not None:
            app.video_stream.stop()
        if cleanup_tmp:
            shutil.rmtree(data_dir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

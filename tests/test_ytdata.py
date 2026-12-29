# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/ytdata.py (serialization, dead login, fixed fields)."""

import os
import shutil
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import cookies
import ytdata

COOKIE_TEXT = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-APISID-XYZ\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tLOGIN_INFO\tINV-LOGIN-XYZ\n"
)


class AuthTests(unittest.TestCase):
    def test_build_auth_sets_browser_user_agent(self):
        parsed = cookies.parse(COOKIE_TEXT)
        headers = ytdata.build_auth(parsed, now=1700000000)
        self.assertIn("Mozilla/5.0", headers["User-Agent"])
        self.assertNotIn("python-requests", headers["User-Agent"].lower())
        self.assertTrue(headers["Authorization"].startswith("SAPISIDHASH 1700000000 "))
        self.assertIn("__Secure-3PAPISID=INV-APISID-XYZ", headers["Cookie"])

    def test_build_auth_without_apisid_raises_login_required(self):
        parsed = cookies.parse("# Netscape HTTP Cookie File\n"
                               ".youtube.com\tTRUE\t/\tTRUE\t0\tYSC\tx\n")
        with self.assertRaises(ytdata.YtDataError) as ctx:
            ytdata.build_auth(parsed)
        self.assertEqual(ctx.exception.code, "login_required")


class ExtractionTests(unittest.TestCase):
    def test_playlists_put_liked_music_first_and_strip_extra(self):
        raw = [
            {"playlistId": "PLone", "title": "First", "count": "12",
             "secretToken": "NOPE"},
            {"playlistId": "LM", "title": "Liked Music", "count": 50},
            {"playlistId": "PLtwo", "title": "No Count", "count": None},
            {"playlistId": "../bad", "title": "Ignored"},
        ]
        pls = ytdata.extract_playlists(raw)
        self.assertEqual([p["id"] for p in pls], ["LM", "PLone", "PLtwo"])
        self.assertEqual(pls[0]["count"], 50)
        self.assertEqual(pls[1]["count"], 12)
        self.assertNotIn("count", pls[2])
        self.assertNotIn("secretToken", pls[1])

    def test_track_strips_feedback_tokens_and_omits_unknown_fields(self):
        raw = {
            "videoId": "aqz-KE-bpKQ",
            "title": "Song\x00Title",
            "artists": [{"name": "A1", "id": "UC1"}, {"name": "A2"}],
            "album": {"name": "Alb", "id": "MPRE1"},
            "duration": "3:45",
            "isAvailable": True,
            "feedbackTokens": {"add": "SECRET-TOKEN", "remove": "SECRET-2"},
            "thumbnails": [{"url": "https://lh3.googleusercontent.com/secret"}],
            "setVideoId": "SET123",
        }
        t = ytdata.extract_track(raw, cached_ids={"aqz-KE-bpKQ"})
        self.assertEqual(t, {
            "id": "aqz-KE-bpKQ",
            "title": "SongTitle",
            "artist": "A1, A2",
            "album": "Alb",
            "duration": 225,
            "playable": True,
            "cached": True,
        })
        self.assertNotIn("feedbackTokens", t)
        self.assertNotIn("thumbnails", t)

    def test_album_search_returns_playlist_id(self):
        raw = [
            {
                "playlistId": "OLAK5uy_abc123",
                "browseId": "MPREb_ignored",
                "title": "Album X",
                "artists": [{"name": "Band"}],
                "year": "2024",
                "feedbackTokens": {"add": "SECRET"},
            },
            {"title": "No Playlist ID"},
        ]
        albums = ytdata.extract_search_results(raw, "albums")
        self.assertEqual(len(albums), 1)
        self.assertEqual(albums[0], {
            "id": "OLAK5uy_abc123",
            "title": "Album X",
            "artist": "Band",
            "year": "2024",
        })

    def test_classify_exception_never_leaks_raw_text(self):
        raw_secret = "SAPISID=SUPERSECRET raw response dump"
        err = ytdata.classify_exception(KeyError(raw_secret), is_account_check=True)
        self.assertEqual(err.code, "login_required")
        self.assertNotIn("SUPERSECRET", err.message)

        net_err = ytdata.classify_exception(ConnectionError(raw_secret))
        self.assertEqual(net_err.code, "offline")
        self.assertNotIn("SUPERSECRET", net_err.message)


class FakeYTMusic(object):
    def __init__(self, dead=False, delay=0.0):
        self.dead = dead
        self.delay = delay
        self.calls = []
        self._in_flight = 0
        self.max_concurrent = 0
        self._guard = threading.Lock()

    def _enter(self, name):
        with self._guard:
            self._in_flight += 1
            if self._in_flight > self.max_concurrent:
                self.max_concurrent = self._in_flight
            self.calls.append(name)
        if self.delay:
            time.sleep(self.delay)

    def _leave(self):
        with self._guard:
            self._in_flight -= 1

    def get_account_info(self):
        self._enter("account")
        try:
            if self.dead:
                raise KeyError("raw response containing secret token XYZ")
            return {"accountName": "DemoUser"}
        finally:
            self._leave()

    def get_library_playlists(self, limit=100):
        self._enter("playlists")
        try:
            if self.dead:
                return []  # real ytmusicapi returns [] on dead login!
            return [{"playlistId": "LM", "title": "Liked Music", "count": 2}]
        finally:
            self._leave()

    def get_playlist(self, pid, limit=2000):
        self._enter("playlist:" + pid)
        try:
            if self.dead:
                raise KeyError("raw response for dead login on playlist")
            return {
                "title": "Test List",
                "tracks": [{"videoId": "aqz-KE-bpKQ", "title": "Song 1"}],
            }
        finally:
            self._leave()

    def search(self, query, filter="songs", limit=30):
        self._enter("search:" + query)
        try:
            if self.dead:
                raise KeyError("raw response for dead login on search")
            return [{"videoId": "aqz-KE-bpKQ", "title": "Found " + query}]
        finally:
            self._leave()


class YtDataServiceTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.cookie_path = os.path.join(self.dir, "cookies.txt")
        with open(self.cookie_path, "w", encoding="utf-8") as f:
            f.write(COOKIE_TEXT)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_dead_login_reports_login_required_and_stops_calling_youtube(self):
        client = FakeYTMusic(dead=True)
        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: client,
        )
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.get_playlists()
        self.assertEqual(ctx.exception.code, "login_required")
        self.assertNotIn("secret token", ctx.exception.message)
        self.assertEqual(client.calls, ["account"])  # never called playlists!

        # Second call does NOT hit YouTube again until cookie file changes.
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc.get_playlists()
        self.assertEqual(ctx2.exception.code, "login_required")
        self.assertEqual(client.calls, ["account"])

        # Replacing cookie file on disk clears the block without restart.
        client.dead = False
        tmp = self.cookie_path + ".new"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(COOKIE_TEXT + "# refreshed\n")
        os.replace(tmp, self.cookie_path)

        pls = svc.get_playlists()
        self.assertEqual(len(pls), 1)
        self.assertEqual(svc.get_login_info(), ("ok", "DemoUser"))

    def test_memory_cache_ttl_and_refresh(self):
        now = [100.0]
        client = FakeYTMusic(dead=False)
        svc = ytdata.YtDataService(
            self.cookie_path,
            ttl_seconds=600,
            client_factory=lambda *a, **kw: client,
            clock=lambda: now[0],
        )
        pl1 = svc.get_playlist("PLabc", cached_ids=set())
        self.assertFalse(pl1["tracks"][0]["cached"])
        # Second call hits memory cache, but refreshes `cached` flag!
        pl2 = svc.get_playlist("PLabc", cached_ids={"aqz-KE-bpKQ"})
        self.assertTrue(pl2["tracks"][0]["cached"])
        self.assertEqual(client.calls.count("playlist:PLabc"), 1)

        # Explicit refresh bypasses cache.
        svc.get_playlist("PLabc", refresh=True, cached_ids=set())
        self.assertEqual(client.calls.count("playlist:PLabc"), 2)

        # Advancing clock past TTL expires cache.
        now[0] += 601.0
        svc.get_playlist("PLabc", cached_ids=set())
        self.assertEqual(client.calls.count("playlist:PLabc"), 3)

    def test_never_two_ytmusicapi_requests_at_once(self):
        client = FakeYTMusic(dead=False, delay=0.05)
        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: client,
        )
        errors = []

        def worker(q):
            try:
                svc.search(q)
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=worker, args=("q%d" % i,))
                   for i in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(errors, [])
        self.assertEqual(client.max_concurrent, 1)

    def test_finding3_routine_cookie_rotation_keeps_login_and_playlist_cache(self):
        client = FakeYTMusic(dead=False)
        svc = ytdata.YtDataService(
            self.cookie_path,
            ttl_seconds=600,
            client_factory=lambda *a, **kw: client,
        )
        svc.get_playlists()
        svc.get_playlist("PLabc")
        self.assertEqual(svc.get_login_info(), ("ok", "DemoUser"))
        self.assertEqual(client.calls.count("playlist:PLabc"), 1)

        # Simulate g4-fetch commit_cookie_copy rotating a session cookie
        # while __Secure-3PAPISID stays identical.
        rotated = (
            COOKIE_TEXT
            + ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tYSC\tROTATED-VALUE\n"
        )
        tmp = self.cookie_path + ".new"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(rotated)
        os.replace(tmp, self.cookie_path)

        # Login state, account name, and 10-minute playlist cache stay intact!
        self.assertEqual(svc.get_login_info(), ("ok", "DemoUser"))
        pl = svc.get_playlist("PLabc")
        self.assertEqual(pl["id"], "PLabc")
        self.assertEqual(client.calls.count("playlist:PLabc"), 1)

        # Installing a DIFFERENT account/session (__Secure-3PAPISID changed)
        # DOES reset login_state and caches.
        other = (
            "# Netscape HTTP Cookie File\n"
            ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-OTHER-SESSION\n"
            ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tLOGIN_INFO\tINV-OTHER-LOGIN\n"
        )
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(other)
        os.replace(tmp, self.cookie_path)
        self.assertEqual(svc.get_login_info(), ("unknown", ""))

    def test_finding5_dead_login_detected_on_refresh_and_direct_playlist_or_search(self):
        # Case A: login was ok, then session expires -> refresh=1 must NOT return []
        client = FakeYTMusic(dead=False)
        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: client,
        )
        self.assertEqual(len(svc.get_playlists()), 1)
        self.assertEqual(svc.get_login_info(), ("ok", "DemoUser"))
        client.dead = True
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.get_playlists(refresh=True)
        self.assertEqual(ctx.exception.code, "login_required")
        self.assertEqual(svc.get_login_info()[0], "login_required")

        # Case B: fresh restart (login='unknown') opening LM directly -> login_required (not youtube_changed)
        dead_client = FakeYTMusic(dead=True)
        svc2 = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: dead_client,
        )
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc2.get_playlist("LM")
        self.assertEqual(ctx2.exception.code, "login_required")

        # Case C: fresh restart searching directly -> login_required
        svc3 = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: dead_client,
        )
        with self.assertRaises(ytdata.YtDataError) as ctx3:
            svc3.search("Garnier")
        self.assertEqual(ctx3.exception.code, "login_required")

    def test_finding7_constructor_network_error_is_offline_503_not_500(self):
        # ytmusicapi 1.12.5 makes a visitor-ID network call in YTMusic()
        def failing_factory(*a, **kw):
            raise ConnectionError("network unreachable")

        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=failing_factory,
        )
        for fn in (
            svc.check_login,
            svc.get_playlists,
            lambda: svc.get_playlist("LM"),
            lambda: svc.search("Garnier"),
        ):
            with self.assertRaises(ytdata.YtDataError) as ctx:
                fn()
            self.assertEqual(ctx.exception.code, "offline")
            self.assertEqual(ctx.exception.http_status, 503)

    def test_v2_finding4_http_403_checks_account_before_declaring_login_dead(self):
        class Fake403Resp(object):
            status_code = 403

        class FakeHttpErr(Exception):
            response = Fake403Resp()

        class ForbiddenPlaylistClient(FakeYTMusic):
            def get_playlist(self, pid, limit=2000):
                self._enter("playlist:" + pid)
                try:
                    raise FakeHttpErr("HTTP 403: Forbidden")
                finally:
                    self._leave()

        # Login is healthy -> 403 on one playlist returns not_available, NOT login_required!
        client = ForbiddenPlaylistClient(dead=False)
        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: client,
        )
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.get_playlist("PLprivate")
        self.assertEqual(ctx.exception.code, "not_available")
        self.assertEqual(svc.get_login_info(), ("ok", "DemoUser"))

        # If login actually died -> 403 triggers account check and marks login_required!
        client.dead = True
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc.get_playlist("PLprivate")
        self.assertEqual(ctx2.exception.code, "login_required")
        self.assertEqual(svc.get_login_info()[0], "login_required")

    def test_v2_finding5_and_8_html_429_and_removed_playlist(self):
        # Response status hook intercepts HTML 429 and 404 BEFORE response.json()
        class FakeResp(object):
            def __init__(self, status_code):
                self.status_code = status_code

        with self.assertRaises(ytdata.YtDataError) as ctx429:
            ytdata._response_status_hook(FakeResp(429))
        self.assertEqual(ctx429.exception.code, "paused")

        with self.assertRaises(ytdata.YtDataError) as ctx404:
            ytdata._response_status_hook(FakeResp(404))
        self.assertEqual(ctx404.exception.code, "not_available")

        # 429 on search calls on_rate_limited callback and returns paused (429)
        paused_events = []

        class RateLimitedClient(FakeYTMusic):
            def search(self, query, filter="songs", limit=30):
                raise ytdata.YtDataError("paused")

            def get_playlist(self, pid, limit=2000):
                raise Exception("Server returned HTTP 400: Requested entity was not found.")

        client = RateLimitedClient(dead=False)
        svc = ytdata.YtDataService(
            self.cookie_path,
            client_factory=lambda *a, **kw: client,
            on_rate_limited=lambda: paused_events.append(True),
        )
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.search("Garnier")
        self.assertEqual(ctx.exception.code, "paused")
        self.assertEqual(ctx.exception.http_status, 429)
        self.assertEqual(paused_events, [True])

        # Removed playlist (HTTP 400 / not found) returns not_available (404), not youtube_changed!
        with self.assertRaises(ytdata.YtDataError) as ctx_rm:
            svc.get_playlist("PLdeleted123")
        self.assertEqual(ctx_rm.exception.code, "not_available")
        self.assertEqual(ctx_rm.exception.http_status, 404)


if __name__ == "__main__":
    unittest.main()


class ParserDumpIsNotARateLimitTests(unittest.TestCase):
    def test_429_inside_a_parser_error_does_not_pause(self):
        exc = KeyError("Unable to find 'x' on {'id': 'a429b', 'rate-limit': 1}")
        self.assertEqual(ytdata.classify_exception(exc, is_playlist=True).code,
                         "youtube_changed")

    def test_real_429_still_pauses(self):
        exc = Exception("Server returned HTTP 429: Too Many Requests.")
        self.assertEqual(ytdata.classify_exception(exc).code, "paused")

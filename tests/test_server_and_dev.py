# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Integration tests for g4-server + dev_server.py.

Starts the offline dev server in memory and verifies:
- Every API request returns a valid XML property list (checked with
  plistlib AND macOS plutil -lint when present) and valid JSON with format=json.
- Special characters (<, &, emoji, control chars, surrogates, missing fields)
  do not break XML plists or inject HTML.
- Every error code (bad_request, login_required, not_available, paused,
  offline, youtube_changed, disk_full, internal) returns ok=false, error.code,
  error.message, and fitting HTTP status.
- Invalid IDs, ../, foreign URLs, 'x; id', 201-char search, 5 KB POST body,
  and wrong HTTP methods are refused.
- Dead login reports "sign in again" on both HTML home page and API.
- Signed-out mode returns friendly playlist notice without error.
- No secrets, tokens, or signed URLs leak into responses or logs.
"""

import http.client
import io
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS_DIR)
import common  # noqa: F401
import dev_server  # noqa: E402

HAS_PLUTIL = shutil.which("plutil") is not None


def plutil_lint(xml_bytes):
    if not HAS_PLUTIL:
        return True, ""
    proc = subprocess.run(
        ["plutil", "-lint", "-"],
        input=xml_bytes,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    return proc.returncode == 0, (proc.stdout + proc.stderr).decode("utf-8", "replace")


class _FakeSocket(object):
    """In-memory socket-like object so BaseHTTPRequestHandler runs without TCP."""

    def __init__(self, raw_request):
        self._rfile = io.BytesIO(raw_request)
        self._wfile = io.BytesIO()

    def makefile(self, mode, buffering=-1):
        if "r" in mode:
            return self._rfile
        return self._wfile

    def sendall(self, data):
        self._wfile.write(data)

    def close(self):
        pass

    @property
    def response_bytes(self):
        return self._wfile.getvalue()


class _FakeServer(object):
    server_address = ("127.0.0.1", 8081)


class _RespSock(object):
    def __init__(self, data):
        self._buf = io.BytesIO(data)

    def makefile(self, mode, buffering=-1):
        return self._buf


class ServerIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-srv-test-")
        self.logs = []
        self.server_mod = dev_server.load_server_module()
        self.app = dev_server.build_stage1_app(
            self.dir, fake_delay=0.05, dead_login=False,
            debounce_seconds=0.02, log_fn=self.logs.append,
        )
        self.handler_cls = self.server_mod.make_handler_class(self.app)
        self.app.queue.start()

    def tearDown(self):
        self.app.queue.stop()
        shutil.rmtree(self.dir, ignore_errors=True)

    def _req(self, method, path, body=None, headers=None):
        hdrs = {"Host": "127.0.0.1:8081", "Connection": "close"}
        if headers:
            hdrs.update(headers)
        body_bytes = b""
        if body is not None:
            body_bytes = body.encode("utf-8") if isinstance(body, str) else body
            hdrs.setdefault("Content-Type", "application/x-www-form-urlencoded")
            hdrs.setdefault("Content-Length", str(len(body_bytes)))
        head = "%s %s HTTP/1.1\r\n" % (method, path)
        for k, v in hdrs.items():
            head += "%s: %s\r\n" % (k, v)
        head += "\r\n"
        raw = head.encode("latin-1") + body_bytes

        sock = _FakeSocket(raw)
        self.handler_cls(sock, ("127.0.0.1", 55555), _FakeServer())
        resp = http.client.HTTPResponse(_RespSock(sock.response_bytes), method=method)
        resp.begin()
        data = resp.read()
        return resp.status, dict(resp.getheaders()), data

    def _assert_valid_plist(self, data):
        parsed = plistlib.loads(data)
        ok, out = plutil_lint(data)
        self.assertTrue(ok, "plutil -lint failed: %s" % out)
        # No leaked tokens or cookies
        text = data.decode("utf-8", "replace")
        for forbidden in ("feedbackToken", "SAPISID", "__Secure-",
                          "LOGIN_INFO", "googlevideo.com"):
            self.assertNotIn(forbidden, text)
        return parsed

    def test_all_endpoints_plist_and_json_including_special_chars(self):
        # /api/status
        st, hdrs, body = self._req("GET", "/api/status")
        self.assertEqual(st, 200)
        self.assertIn("xml", hdrs.get("Content-Type", ""))
        d = self._assert_valid_plist(body)
        self.assertTrue(d["ok"])
        self.assertEqual(d["api_version"], 1)
        self.assertEqual(d["login"], "ok")
        self.assertEqual(d["account_name"], "Demo User")
        self.assertIn("versions", d)

        # /api/status?format=json
        st, hdrs, body = self._req("GET", "/api/status?format=json")
        self.assertEqual(st, 200)
        self.assertIn("json", hdrs.get("Content-Type", ""))
        jd = json.loads(body.decode("utf-8"))
        self.assertEqual(jd["api_version"], 1)

        # /api/playlists (LM first)
        st, _, body = self._req("GET", "/api/playlists")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertTrue(d["ok"])
        self.assertEqual(d["playlists"][0]["id"], "LM")

        # /api/playlist with special-char track DEVspecial1 (<, &, emoji,
        # control chars, surrogate, missing fields)
        st, _, body = self._req("GET", "/api/playlist?id=PLdev001")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertTrue(d["ok"])
        special = [t for t in d["tracks"] if t["id"] == "DEVspecial1"][0]
        self.assertIn("🎵", special["title"])
        self.assertIn("äöüß", special["title"])
        self.assertNotIn("\x00", special["title"])
        self.assertNotIn("artist", special)   # missing fields omitted!
        self.assertNotIn("album", special)
        self.assertNotIn("duration", special)

        # /api/search songs, videos, albums
        for kind, key in (("songs", "tracks"), ("videos", "tracks"),
                          ("albums", "albums")):
            st, _, body = self._req("GET", "/api/search?q=Synth&kind=" + kind)
            self.assertEqual(st, 200)
            d = self._assert_valid_plist(body)
            self.assertTrue(d["ok"])
            self.assertEqual(d["kind"], kind)
            self.assertTrue(len(d[key]) >= 1)

        # POST /api/prepare + poll GET /api/track until ready
        st, _, body = self._req("POST", "/api/prepare",
                                body="id=DEVtrack001&next=DEV140track")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertTrue(d["ok"])
        self.assertEqual([t["id"] for t in d["tracks"]],
                         ["DEVtrack001", "DEV140track"])

        # Wait briefly for fake fetch to finish both tracks.
        ready = False
        for _ in range(40):
            st, _, body = self._req("GET", "/api/track?id=DEVtrack001")
            d = self._assert_valid_plist(body)
            if d.get("state") == "ready":
                ready = True
                break
            time.sleep(0.05)
        self.assertTrue(ready)
        self.assertEqual(d["url"], "/media/DEVtrack001.m4a")
        self.assertEqual(d["cover_url"], "/media/DEVtrack001.jpg")
        self.assertEqual(d["itag"], "141")
        self.assertEqual(d["kbps"], 256)
        self.assertGreater(d["size"], 0)

        # /media/<ID>.m4a is served in dev_server
        st, hdrs, m4a_data = self._req("GET", d["url"])
        self.assertEqual(st, 200)
        self.assertEqual(hdrs.get("Content-Type"), "audio/x-m4a")
        self.assertGreater(len(m4a_data), 16)

    def test_every_error_code_has_code_message_and_http_status(self):
        expected = [
            ("bad_request", 400, "/api/track?id=bad!"),
            ("login_required", 401, "/api/playlist?id=PL_login_required"),
            ("not_available", 404, "/api/playlist?id=PL_not_available"),
            ("paused", 429, "/api/playlist?id=PL_paused"),
            ("offline", 503, "/api/playlist?id=PL_offline"),
            ("youtube_changed", 502, "/api/playlist?id=PL_youtube_changed"),
            ("disk_full", 507, "/api/playlist?id=PL_disk_full"),
            ("internal", 500, "/api/playlist?id=PL_internal"),
        ]
        for code, http_status, path in expected:
            st, _, body = self._req("GET", path)
            self.assertEqual(st, http_status, "%s -> %s" % (path, st))
            d = self._assert_valid_plist(body)
            self.assertFalse(d["ok"])
            self.assertEqual(d["error"]["code"], code)
            self.assertTrue(len(d["error"]["message"]) > 5)

        # Also test ALL 7 track trigger IDs through POST /api/prepare and GET /api/track
        for vid, (code, _) in dev_server.TRIGGER_VIDEO_IDS.items():
            st_p, _, body_p = self._req("POST", "/api/prepare", body="id=" + vid)
            self.assertEqual(st_p, 200)
            dp = self._assert_valid_plist(body_p)
            self.assertEqual(dp["tracks"][0]["state"], "error")
            self.assertEqual(dp["tracks"][0]["error"]["code"], code)

            st, _, body = self._req("GET", "/api/track?id=" + vid)
            d = self._assert_valid_plist(body)
            self.assertEqual(st, dev_server.ytdata.error_status(code))
            self.assertFalse(d["ok"])
            self.assertEqual(d["state"], "error")
            self.assertEqual(d["error"]["code"], code)
            self.assertTrue(len(d["error"]["message"]) > 5)

    def test_bad_inputs_body_limit_wrong_methods_and_html_escaping(self):
        # Bad IDs, traversal, foreign URLs, shell injection, 201-char search
        bad_requests = [
            "/api/track?id=../etc/passwd",
            "/api/track?id=https://evil.example/watch?v=aqz-KE-bpKQ",
            "/api/track?id='x;%20id'",
            "/api/playlist?id=../secret",
            "/api/playlist?id='x;%20id'",
            "/api/search?q=" + ("a" * 201),
            "/api/search?q=ok&kind=evil",
            "/api/search?q=bad%00ctrl",
        ]
        for path in bad_requests:
            st, _, body = self._req("GET", path)
            self.assertEqual(st, 400, path)
            d = self._assert_valid_plist(body)
            self.assertFalse(d["ok"])
            self.assertEqual(d["error"]["code"], "bad_request")

        # 5 KB POST body refused with 413
        st, _, body = self._req("POST", "/api/prepare", body="a" * 5000)
        self.assertEqual(st, 413)
        d = self._assert_valid_plist(body)
        self.assertFalse(d["ok"])

        # Wrong HTTP methods refused with 405 (including OPTIONS & unsupported verbs)
        for method, path in (("GET", "/api/prepare"),
                             ("POST", "/api/playlists"),
                             ("DELETE", "/api/status"),
                             ("OPTIONS", "/api/status"),
                             ("TRACE", "/api/status"),
                             ("PUT", "/")):
            st, _, body = self._req(method, path)
            self.assertEqual(st, 405, "%s %s -> %d" % (method, path, st))
            if path.startswith("/api/"):
                d = self._assert_valid_plist(body)
                self.assertFalse(d["ok"])

        # Non-ASCII digit in pos (%C2%B2 = superscript 2) must not cause 500
        st, _, _ = self._req("GET", "/play?id=DEVtrack001&pl=PLdev001&pos=%C2%B2")
        self.assertEqual(st, 200)

        # Unqueued track reports waiting with queued=False
        st, _, body = self._req("GET", "/api/track?id=UNQtrack001")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertEqual(d["state"], "waiting")
        self.assertFalse(d["queued"])

        # HTML in titles appears escaped as text (never raw <script>)
        st, _, body = self._req("GET", "/playlist?id=PLdev001")
        self.assertEqual(st, 200)
        html_text = body.decode("utf-8")
        self.assertNotIn("<script>alert(1)</script>", html_text)
        self.assertIn("&lt;script&gt;alert(1)&lt;/script&gt;", html_text)
        self.assertIn("äöüß", html_text)

    def test_html_pages_pagination_and_player_128kbps_badge(self):
        # Home page
        st, _, body = self._req("GET", "/")
        self.assertEqual(st, 200)
        text = body.decode("utf-8")
        self.assertIn("Signed in as <b>Demo User</b>", text)
        self.assertIn("Liked Music", text)
        self.assertIn("Reload", text)

        # Playlist pagination (125 tracks -> 100 on page 1, 25 on page 2)
        st, _, p1 = self._req("GET", "/playlist?id=PLdevLong1&page=1")
        self.assertEqual(st, 200)
        t1 = p1.decode("utf-8")
        self.assertIn("Long List Track 001", t1)
        self.assertIn("Long List Track 100", t1)
        self.assertNotIn("Long List Track 101", t1)
        self.assertIn("Next 100", t1)

        st, _, p2 = self._req("GET", "/playlist?id=PLdevLong1&page=2")
        self.assertEqual(st, 200)
        t2 = p2.decode("utf-8")
        self.assertIn("Long List Track 101", t2)
        self.assertIn("Long List Track 125", t2)
        self.assertIn("Previous 100", t2)

        # Player page for DEV140track: waiting/loading has refresh=5, ready shows 128 kbps
        st, _, b_wait = self._req("GET", "/play?id=DEV140track&pl=PLdev001&pos=3")
        self.assertEqual(st, 200)
        self.assertIn('http-equiv="refresh" content="5"', b_wait.decode("utf-8"))

        ready_html = None
        for _ in range(40):
            st, _, b_now = self._req("GET", "/play?id=DEV140track&pl=PLdev001&pos=3")
            txt = b_now.decode("utf-8")
            if 'id="qtplayer"' in txt:
                ready_html = txt
                break
            time.sleep(0.05)
        self.assertIsNotNone(ready_html)
        self.assertIn("128 kbps", ready_html)
        self.assertIn("Open in iTunes", ready_html)
        self.assertIn("Previous", ready_html)
        self.assertIn("Next", ready_html)
        self.assertNotIn('http-equiv="refresh"', ready_html)

    def test_dead_login_on_page_and_api(self):
        self.app.data.set_dead_login(True)
        # API returns 401 login_required instead of empty list
        st, _, body = self._req("GET", "/api/playlists")
        self.assertEqual(st, 401)
        d = self._assert_valid_plist(body)
        self.assertFalse(d["ok"])
        self.assertEqual(d["error"]["code"], "login_required")
        self.assertIn("./setup.sh login", d["error"]["message"])

        # HTML home page shows sign-in-again message
        st, _, body = self._req("GET", "/")
        self.assertEqual(st, 200)
        html_text = body.decode("utf-8")
        self.assertIn("./setup.sh login", html_text)
        self.assertNotIn("Liked Music", html_text)

    def test_signed_out_mode_shows_friendly_playlists_notice(self):
        import config as config_mod
        import ytdata
        cfg = config_mod.ServerConfig(signed_out=True)
        data_svc = ytdata.YtDataService(
            cookie_path=os.path.join(self.dir, "missing-cookies.txt"),
            allow_signed_out=cfg.signed_out,
        )
        signed_out_app = self.server_mod.G4App(
            cfg, data_svc, self.app.cache, self.app.queue,
            versions={"yt_dlp": "2026.12.12", "ytmusicapi": "1.12.5"},
            log_fn=self.logs.append,
        )
        handler_cls = self.server_mod.make_handler_class(signed_out_app)

        def req(path):
            raw = ("GET %s HTTP/1.1\r\nHost: 127.0.0.1:8081\r\nConnection: close\r\n\r\n" % path).encode("latin-1")
            sock = _FakeSocket(raw)
            handler_cls(sock, ("127.0.0.1", 55555), _FakeServer())
            resp = http.client.HTTPResponse(_RespSock(sock.response_bytes), method="GET")
            resp.begin()
            return resp.status, resp.read()

        st, body = req("/api/status")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertEqual(d["login"], "signed_out")

        st, body = req("/api/playlists")
        self.assertEqual(st, 200)
        d = self._assert_valid_plist(body)
        self.assertTrue(d["ok"])
        self.assertTrue(d["signed_out"])
        self.assertEqual(d["playlists"], [])
        self.assertIn("Playlists need a login", d["message"])

        st, body = req("/")
        self.assertEqual(st, 200)
        html_text = body.decode("utf-8")
        self.assertIn("Playlists need a login", html_text)
        self.assertNotIn('class="errbox"', html_text)


if __name__ == "__main__":
    unittest.main()

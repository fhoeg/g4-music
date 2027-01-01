# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for Pi operations: g4-update, g4-verify, and g4-fetch options."""

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS_DIR)
import common  # noqa: E402


def _load_bin(name, mod_name):
    return common.load_script(
        mod_name, os.path.join(common.ROOT, "pi", "bin", name))


g4_update = _load_bin("g4-update", "g4_update_mod")
g4_verify = _load_bin("g4-verify", "g4_verify_mod")
g4_fetch = _load_bin("g4-fetch", "g4_fetch_opts_mod")


class UpdateTests(unittest.TestCase):
    """g4-update installs, compares capabilities against previous venv, rolls back."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-update-test-")
        self.base = os.path.join(self.dir, "opt")
        self.media = os.path.join(self.dir, "media")
        self.cfg = os.path.join(self.dir, "g4music.conf")
        self.cookies = os.path.join(self.dir, "cookies.txt")
        os.makedirs(self.media)
        with open(self.cfg, "w", encoding="utf-8") as f:
            f.write("[server]\nbrand_account = 12345\nsigned_out = no\n")
        with open(self.cookies, "w", encoding="utf-8") as f:
            f.write("# Netscape HTTP Cookie File\n")
        os.makedirs(os.path.join(self.base, "venv", "bin"))

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_parse_specs_and_nightly_pre(self):
        specs, explicit = g4_update.parse_specs([])
        self.assertFalse(explicit)
        self.assertEqual(specs, {"yt-dlp": None, "ytmusicapi": None})

        specs, explicit = g4_update.parse_specs(["yt-dlp==2026.12.20.dev1"])
        self.assertTrue(explicit)
        pkgs, use_pre = g4_update.build_pip_packages(
            specs, explicit, {"yt-dlp": "2026.12.12", "ytmusicapi": "1.12.5"})
        self.assertTrue(use_pre)
        self.assertIn("yt-dlp[default,deno]==2026.12.20.dev1", pkgs)
        self.assertIn("ytmusicapi==1.12.5", pkgs)

        for bad in ("flask==1.0", "yt-dlp>=1.0", "--index-url=http://evil"):
            with self.assertRaises(g4_update.UpdateError):
                g4_update.parse_specs([bad])

    def test_pick_test_video_id_prefers_cached_141_then_any_cached_then_bbb(self):
        # Empty media dir -> freely licensed Big Buck Bunny fallback
        self.assertEqual(
            g4_update.pick_test_video_id(self.media),
            g4_update.DEFAULT_TEST_VIDEO_ID,
        )
        # Cached 140 track
        open(os.path.join(self.media, "CACtrack140.m4a"), "wb").close()
        with open(os.path.join(self.media, "CACtrack140.json"), "w") as f:
            json.dump({"itag": "140"}, f)
        self.assertEqual(g4_update.pick_test_video_id(self.media), "CACtrack140")
        # Cached 141 track preferred when prefer_141=True
        open(os.path.join(self.media, "ZZZtrack141.m4a"), "wb").close()
        with open(os.path.join(self.media, "ZZZtrack141.json"), "w") as f:
            json.dump({"itag": "141"}, f)
        self.assertEqual(
            g4_update.pick_test_video_id(self.media, prefer_141=True),
            "ZZZtrack141",
        )

    def test_compare_capabilities_signed_out_and_signed_in(self):
        # Signed-out: 140 -> 140 succeeds
        ok, _ = g4_update.compare_capabilities(
            {"has_141": False, "has_140": True, "has_login": False},
            {"has_141": False, "has_140": True, "has_login": False},
        )
        self.assertTrue(ok)

        # Signed-out: 140 -> neither fails
        ok, detail = g4_update.compare_capabilities(
            {"has_141": False, "has_140": True, "has_login": False},
            {"has_141": False, "has_140": False, "has_login": False},
        )
        self.assertFalse(ok)
        self.assertIn("playable audio", detail)

        # Signed-in non-Premium: 140 + playlists -> 140 + playlists succeeds
        ok, _ = g4_update.compare_capabilities(
            {"has_141": False, "has_140": True, "probe_ok": True,
             "playlists": 4, "has_login": True},
            {"has_141": False, "has_140": True, "probe_ok": True,
             "playlists": 4, "has_login": True},
        )
        self.assertTrue(ok)

        # Signed-in Premium: losing 141 (141 -> 140 only) is a regression -> fails!
        ok, detail = g4_update.compare_capabilities(
            {"has_141": True, "has_140": True, "probe_ok": True,
             "playlists": 4, "has_login": True},
            {"has_141": False, "has_140": True, "probe_ok": True,
             "playlists": 4, "has_login": True},
        )
        self.assertFalse(ok)
        self.assertIn("lost 256 kbps", detail)

        # Signed-in: losing playlists (4 -> 0) fails!
        ok, detail = g4_update.compare_capabilities(
            {"has_141": False, "has_140": True, "probe_ok": True,
             "playlists": 4, "has_login": True},
            {"has_141": False, "has_140": True, "probe_ok": True,
             "playlists": 0, "has_login": True},
        )
        self.assertFalse(ok)
        self.assertIn("lost library playlists", detail)

        # Recovery: old broken -> new working succeeds!
        ok, _ = g4_update.compare_capabilities(
            {"has_141": False, "has_140": False, "probe_ok": False,
             "playlists": 0, "has_login": True},
            {"has_141": True, "has_140": True, "probe_ok": True,
             "playlists": 3, "has_login": True},
        )
        self.assertTrue(ok)

    def test_regression_rolls_back_automatically(self):
        svc_events = []
        calls = []

        def fake_build(new_dir, pkgs, use_pre):
            os.makedirs(os.path.join(new_dir, "bin"), exist_ok=True)

        def fake_probe(cfg, vid):
            calls.append((cfg.brand_account, vid))
            if len(calls) == 1:
                # Old venv offered 141
                return {"has_141": True, "has_140": True, "probe_ok": True,
                        "playlists": 5, "has_login": True}
            # New venv regressed to 140 only
            return {"has_141": False, "has_140": True, "probe_ok": True,
                    "playlists": 5, "has_login": True}

        with self.assertRaises(g4_update.UpdateError) as ctx:
            g4_update.run_update(
                ["yt-dlp==2026.12.99"],
                self.base, self.cfg,
                build_venv_fn=fake_build,
                service_ctl_fn=svc_events.append,
                probe_fn=fake_probe,
                version_fn=lambda d: {"yt-dlp": "2026.12.12", "ytmusicapi": "1.12.5"},
                media_dir=self.media,
                cookie_file=self.cookies,
                timestamp="20261225-180000",
            )
        self.assertIn("automatically rolled back", str(ctx.exception))
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0][1], g4_update.DEFAULT_TEST_VIDEO_ID)
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.base, "venv"))),
                         "initial")
        self.assertFalse(os.path.exists(
            os.path.join(self.base, "venvs", "20261225-180000")))
        self.assertEqual(svc_events, ["stop", "start"])

    def test_signed_out_update_succeeds_without_login(self):
        with open(self.cfg, "w", encoding="utf-8") as f:
            f.write("[server]\nsigned_out = yes\n")
        os.remove(self.cookies)
        svc_events = []

        def fake_build(new_dir, pkgs, use_pre):
            os.makedirs(os.path.join(new_dir, "bin"), exist_ok=True)

        def fake_probe(cfg, vid):
            self.assertTrue(cfg.signed_out)
            return {"has_141": False, "has_140": True, "probe_ok": False,
                    "playlists": 0, "has_login": False}

        new1, _ = g4_update.run_update(
            [], self.base, self.cfg,
            build_venv_fn=fake_build,
            service_ctl_fn=svc_events.append,
            probe_fn=fake_probe,
            version_fn=lambda d: {"yt-dlp": "2026.12.20", "ytmusicapi": "1.12.5"},
            media_dir=self.media,
            cookie_file=self.cookies,
            timestamp="20261225-180500",
        )
        self.assertEqual(os.path.basename(new1), "20261225-180500")
        self.assertEqual(svc_events, ["stop", "start"])

    def test_success_prunes_old_and_manual_rollback_works(self):
        svc_events = []

        def fake_build(new_dir, pkgs, use_pre):
            os.makedirs(os.path.join(new_dir, "bin"), exist_ok=True)

        ok_cap = {"has_141": True, "has_140": True, "probe_ok": True,
                  "playlists": 3, "has_login": True}

        new1, _ = g4_update.run_update(
            [], self.base, self.cfg,
            build_venv_fn=fake_build,
            service_ctl_fn=svc_events.append,
            probe_fn=lambda cfg, vid: dict(ok_cap),
            version_fn=lambda d: {"yt-dlp": os.path.basename(d), "ytmusicapi": "1.12.5"},
            media_dir=self.media,
            cookie_file=self.cookies,
            timestamp="20261225-180001",
        )
        self.assertEqual(os.path.basename(new1), "20261225-180001")

        new2, _ = g4_update.run_update(
            [], self.base, self.cfg,
            build_venv_fn=fake_build,
            service_ctl_fn=svc_events.append,
            probe_fn=lambda cfg, vid: dict(ok_cap),
            version_fn=lambda d: {"yt-dlp": os.path.basename(d), "ytmusicapi": "1.12.5"},
            media_dir=self.media,
            cookie_file=self.cookies,
            timestamp="20261225-180002",
        )
        venvs = sorted(n for n in os.listdir(os.path.join(self.base, "venvs"))
                       if not n.startswith("."))
        self.assertEqual(venvs, ["20261225-180001", "20261225-180002"])

        rolled, vers = g4_update.run_rollback(
            self.base,
            service_ctl_fn=svc_events.append,
            version_fn=lambda d: {"yt-dlp": os.path.basename(d), "ytmusicapi": "1.12.5"},
        )
        self.assertEqual(os.path.basename(rolled), "20261225-180001")
        self.assertEqual(vers["yt-dlp"], "20261225-180001")
        self.assertEqual(os.path.realpath(os.path.join(self.base, "venv")),
                         os.path.realpath(rolled))

    def test_selftest_output_parsers(self):
        self.assertEqual(
            g4_update.parse_diagnose_output(0, "itag 141 offered: yes\nitag 140 offered: yes\n"),
            {"has_141": True, "has_140": True},
        )
        self.assertEqual(
            g4_update.parse_diagnose_output(0, "itag 141 offered: NO\nitag 140 offered: yes\n"),
            {"has_141": False, "has_140": True},
        )
        self.assertEqual(
            g4_update.parse_diagnose_output(1, "itag 141 offered: yes\n"),
            {"has_141": False, "has_140": False},
        )
        self.assertEqual(
            g4_update.parse_probe_output(0, "library playlists for user 123: 12\n"),
            {"probe_ok": True, "playlists": 12},
        )
        self.assertEqual(
            g4_update.parse_probe_output(0, "library playlists: 0\n"),
            {"probe_ok": True, "playlists": 0},
        )
        self.assertEqual(
            g4_update.parse_probe_output(1, "library playlists: 12\n"),
            {"probe_ok": False, "playlists": 0},
        )

    def test_exception_or_start_failure_rolls_back_and_restarts_old(self):
        svc_events = []

        def fake_build(new_dir, pkgs, use_pre):
            os.makedirs(os.path.join(new_dir, "bin"), exist_ok=True)

        def interrupted_probe(cfg, vid):
            raise KeyboardInterrupt()

        with self.assertRaises(g4_update.UpdateError) as ctx:
            g4_update.run_update(
                [], self.base, self.cfg,
                build_venv_fn=fake_build,
                service_ctl_fn=svc_events.append,
                probe_fn=interrupted_probe,
                version_fn=lambda d: {"yt-dlp": "1", "ytmusicapi": "1"},
                media_dir=self.media,
                cookie_file=self.cookies,
                timestamp="20261225-181000",
            )
        self.assertIn("automatically rolled back", str(ctx.exception))
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.base, "venv"))),
                         "initial")
        self.assertFalse(os.path.exists(
            os.path.join(self.base, "venvs", "20261225-181000")))
        self.assertEqual(svc_events, ["stop", "start"])

        start_calls = []

        def flaky_service(action):
            start_calls.append(action)
            if action == "start" and len(start_calls) == 2:
                raise g4_update.UpdateError("g4-server crashed on new venv")

        ok_cap = {"has_141": False, "has_140": True, "probe_ok": True,
                  "playlists": 1, "has_login": True}
        with self.assertRaises(g4_update.UpdateError) as ctx2:
            g4_update.run_update(
                [], self.base, self.cfg,
                build_venv_fn=fake_build,
                service_ctl_fn=flaky_service,
                probe_fn=lambda cfg, vid: dict(ok_cap),
                version_fn=lambda d: {"yt-dlp": "1", "ytmusicapi": "1"},
                media_dir=self.media,
                cookie_file=self.cookies,
                timestamp="20261225-181001",
            )
        self.assertIn("automatically rolled back", str(ctx2.exception))
        self.assertEqual(os.path.basename(os.path.realpath(os.path.join(self.base, "venv"))),
                         "initial")
        self.assertFalse(os.path.exists(
            os.path.join(self.base, "venvs", "20261225-181001")))
        self.assertEqual(start_calls, ["stop", "start", "start"])

    def test_loaded_scripts_have_file_and_spec_location(self):
        for mod in (g4_update, g4_verify, g4_fetch):
            self.assertTrue(getattr(mod, "__file__", None))
            self.assertTrue(mod.__spec__.has_location)

    def test_diagnose_timeout_allows_slow_first_run(self):
        import inspect
        sig = inspect.signature(g4_update.default_probe_capabilities)
        self.assertGreaterEqual(sig.parameters["diagnose_timeout"].default, 300)
        self.assertGreaterEqual(sig.parameters["probe_timeout"].default, 120)

    def test_nginx_413_plist_and_504_timeout_and_no_test_routes(self):
        import plistlib
        import re
        conf_path = os.path.join(common.ROOT, "pi", "etc", "nginx",
                                 "g4music.conf")
        with open(conf_path, encoding="utf-8") as f:
            conf = f.read()
        self.assertIn("error_page 502 503 =503 @g4_down;", conf)
        self.assertIn("error_page 504 =504 @g4_timeout;", conf)
        self.assertIn("error_page 413 =413 @api_413;", conf)
        self.assertNotIn("location /test/", conf)
        self.assertNotIn("location /test-norange/", conf)
        m = re.search(r"return 413 '([^']+)';", conf)
        self.assertIsNotNone(m)
        xml_bytes = m.group(1).encode("utf-8")
        self.assertNotIn(b"\\n", xml_bytes)
        parsed = plistlib.loads(xml_bytes)
        self.assertFalse(parsed["ok"])
        self.assertEqual(parsed["error"]["code"], "bad_request")
        if shutil.which("plutil"):
            p = subprocess.run(["plutil", "-lint", "-"], input=xml_bytes,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode, 0, p.stderr)


class VerifyAndFetchHelpersTests(unittest.TestCase):
    def test_parse_listen_addrs(self):
        sample = (
            "State  Recv-Q Send-Q Local Address:Port Peer Address:Port\n"
            "LISTEN 0      128    127.0.0.1:8081     0.0.0.0:*\n"
            "LISTEN 0      511    10.77.0.1:8080     0.0.0.0:*\n"
            "LISTEN 0      128    0.0.0.0:22         0.0.0.0:*\n"
        )
        self.assertEqual(g4_verify.parse_listen_addrs(sample, 8081), ["127.0.0.1"])
        exposed = "LISTEN 0 128 0.0.0.0:8081 0.0.0.0:*\n"
        self.assertEqual(g4_verify.parse_listen_addrs(exposed, 8081), ["0.0.0.0"])

    def test_verify_omits_nginx_logs_and_rpi_connect_is_note(self):
        # print_evidence must never touch or print nginx access logs
        orig_run = g4_verify.run
        calls = []

        def fake_run(cmd, **kw):
            calls.append(cmd)
            if cmd[0] == "pgrep":
                return subprocess.CompletedProcess(cmd, 0, "42 rpi-connectd\n", "")
            return subprocess.CompletedProcess(cmd, 0, "table inet g4 {}\n", "")

        g4_verify.run = fake_run
        try:
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                res = g4_verify.check_rpi_connect(True)
                g4_verify.print_evidence()
            out = buf.getvalue()
            self.assertTrue(res)  # rpi-connect is a NOTE, never a FAIL
            self.assertIn("NOTE", out)
            self.assertNotIn("FAIL", out)
            self.assertNotIn("g4music-access.log", out)
            self.assertFalse(any("tail" in c for c in calls))
        finally:
            g4_verify.run = orig_run

    def test_verify_range_skips_when_eth0_unplugged(self):
        tmp = tempfile.mkdtemp(prefix="g4-verify-unplugged-")
        orig_media = g4_verify.layout.MEDIA_DIR
        orig_run = g4_verify.run
        try:
            open(os.path.join(tmp, "aqz-KE-bpKQ.m4a"), "wb").close()
            g4_verify.layout.MEDIA_DIR = tmp
            g4_verify.run = lambda cmd, **kw: subprocess.CompletedProcess(cmd, 0, "", "")
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                ok = g4_verify.check_range_support(True)
            self.assertTrue(ok)
            self.assertIn("SKIP", buf.getvalue())
            self.assertIn("cable unplugged", buf.getvalue())
        finally:
            g4_verify.layout.MEDIA_DIR = orig_media
            g4_verify.run = orig_run
            shutil.rmtree(tmp, ignore_errors=True)

    def test_g4_fetch_allow_signed_out_and_print_na(self):
        opts = g4_fetch.parse_options(["--allow-signed-out", "aqz-KE-bpKQ"])
        self.assertTrue(opts["allow_signed_out"])
        self.assertEqual(opts["rest"], ["aqz-KE-bpKQ"])
        info = g4_fetch.parse_print_lines(
            "FORMAT=141\nTITLE=Song\nARTIST=NA\nALBUM=My Album\n")
        self.assertEqual(info["ARTIST"], "")
        self.assertEqual(info["ALBUM"], "My Album")

    def test_verify_library_save_code_checks_permissions(self):
        tmp = tempfile.mkdtemp(prefix="g4-verify-lib-")
        orig_lib = g4_verify.layout.LIB_DIR
        try:
            g4_verify.layout.LIB_DIR = tmp
            # Absent file -> passes silently
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                self.assertTrue(g4_verify.check_library_save_code(True))
            # World-writable file -> fails
            target = os.path.join(tmp, "librarysave.py")
            open(target, "w").close()
            os.chmod(target, 0o666)
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                self.assertFalse(g4_verify.check_library_save_code(True))
            self.assertIn("FAIL", buf.getvalue())
        finally:
            g4_verify.layout.LIB_DIR = orig_lib
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()

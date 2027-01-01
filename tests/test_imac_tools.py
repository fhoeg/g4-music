# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Offline unit and end-to-end tests for g4build.sh and tools/imac-log.

Covers:
- 100 KB UTF-8 text with umlauts arrives unchanged across many chunks
- Missing piece is reported and fails cleanly without writing corrupt output
- Log lines from addresses other than 10.77.0.2 are ignored
- Control characters and ANSI escapes are removed while preserving LF/TAB/UTF-8
- Build log upload is opt-in (--send-log / SEND_LOG=1)
- Failed build shows <= 10 error lines and keeps the old app
- Video build verifies MPlayer DMG SHA-1 and mplayer binary SHA-1
- `probe` collects versions and header words across symlinked Headers dirs
- `log` sends app log, crash log tail, and ps memory line
- Static Tiger sh/openssl/mktemp portability checks
"""

import base64
import gzip
import hashlib
import http.server
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile

from common import ROOT, load_script

G4BUILD = os.path.join(ROOT, "tools", "imac", "g4build.sh")
IMAC_LOG = os.path.join(ROOT, "tools", "imac-log")
MAKE_ICNS = os.path.join(ROOT, "tools", "make-icns")

imac_log = load_script("imac_log", IMAC_LOG)
make_icns = load_script("make_icns", MAKE_ICNS)


class _NginxLogServer:
    """Tiny local HTTP server that mimics the Pi's nginx /imac-log/ 404 logging."""

    def __init__(self, log_path, client_ip="10.77.0.2", status_code=404):
        self.log_path = log_path
        self.client_ip = client_ip
        self.status_code = status_code
        self.requests = []
        self._lock = threading.Lock()
        self._server = None
        self._thread = None

    def start(self):
        parent = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                with parent._lock:
                    parent.requests.append(self.path)
                    line = (
                        "25/Dec/2026:19:42:07 +0100|%s|GET %s HTTP/1.1|%d|0"
                        "|range=-|agent=%s|took=0.000\n"
                        % (
                            parent.client_ip,
                            self.path,
                            parent.status_code,
                            self.headers.get("User-Agent", "-"),
                        )
                    )
                    with open(parent.log_path, "a", encoding="utf-8") as fh:
                        fh.write(line)
                self.send_response(parent.status_code)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, fmt, *args):
                pass

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    @property
    def base_url(self):
        host, port = self._server.server_address
        return "http://%s:%d" % (host, port)

    def close(self):
        if self._server is not None:
            self._server.shutdown()
            self._server.server_close()
            self._server = None
        if self._thread is not None:
            self._thread.join(timeout=5)
            self._thread = None


def _make_log_lines_for_payload(run_id, name, text_bytes, ip="10.77.0.2",
                                chunk_size=200, timestamp="25/Dec/2026:20:00:00 +0100"):
    gz = gzip.compress(text_bytes)
    b64 = base64.urlsafe_b64encode(gz).decode("ascii").rstrip("=")
    chunks = [b64[i:i + chunk_size] for i in range(0, len(b64), chunk_size)] or [""]
    total = len(chunks)
    lines = []
    for idx, piece in enumerate(chunks, 1):
        lines.append(
            "%s|%s|GET /imac-log/%s/%s/%d-%d/%s HTTP/1.1|404|153"
            "|range=-|agent=curl/7.13.1|took=0.000\n"
            % (timestamp, ip, run_id, name, idx, total, piece)
        )
    return lines


def _zip_dir(src_dir, zip_path):
    parent = os.path.dirname(os.path.abspath(src_dir))
    base = os.path.basename(os.path.abspath(src_dir))
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for root, _dirs, files in os.walk(src_dir):
            for fname in files:
                full = os.path.join(root, fname)
                arc = os.path.relpath(full, parent)
                zf.write(full, arc)
    return zip_path


class TestImacLogUnit(unittest.TestCase):
    """Direct unit tests of tools/imac-log parsing, filtering, and sanitization."""

    def test_ignores_other_ips_including_conflicting_pieces(self):
        real_text = "Real iMac log äöü\n"
        fake_text = "Spoofed attacker log\n"
        real_lines = _make_log_lines_for_payload(
            "20261225-190000-100", "build", real_text.encode("utf-8"),
            ip="10.77.0.2", chunk_size=15,
        )
        # Spoofed conflicting chunk for same run+name from 10.77.0.1
        spoof_conflict = _make_log_lines_for_payload(
            "20261225-190000-100", "build", fake_text.encode("utf-8"),
            ip="10.77.0.1", chunk_size=15,
        )
        # Spoofed newer run from home network / localhost
        spoof_newer = _make_log_lines_for_payload(
            "20261225-235959-999", "build", fake_text.encode("utf-8"),
            ip="198.51.100.50", chunk_size=50,
        )
        spoof_local = _make_log_lines_for_payload(
            "20261225-235959-998", "build", fake_text.encode("utf-8"),
            ip="127.0.0.1", chunk_size=50,
        )
        spoof_neighbor = _make_log_lines_for_payload(
            "20261225-235959-997", "build", fake_text.encode("utf-8"),
            ip="10.77.0.3", chunk_size=50,
        )

        all_lines = spoof_conflict + real_lines + spoof_newer + spoof_local + spoof_neighbor
        runs, ignored = imac_log.parse_log_lines(all_lines)
        self.assertEqual(list(runs.keys()), ["20261225-190000-100"])
        self.assertGreater(ignored, 0)
        text, err = runs["20261225-190000-100"]["build"].decode()
        self.assertIsNone(err)
        self.assertEqual(text, real_text)

    def test_strips_control_chars_and_ansi_preserves_utf8_and_tabs(self):
        dirty = (
            "ok\tline 1 äöüÄÖÜß\r\n"
            "\x1b[31mred error\x1b[0m\n"
            "\x1b]0;evil terminal title\x07after osc\n"
            "null\x00bell\x07bs\x08del\x7fc1\x85\x9bclean\n"
        )
        cleaned = imac_log.sanitize_log_text(dirty)
        self.assertEqual(
            cleaned,
            "ok\tline 1 äöüÄÖÜß\nred error\nafter osc\nnullbellbsdelc1clean\n",
        )
        for ch in cleaned:
            code = ord(ch)
            self.assertTrue(
                ch in ("\n", "\t") or (code >= 0x20 and code != 0x7F and not (0x80 <= code <= 0x9F)),
                "unexpected control char U+%04X" % code,
            )

    def test_missing_piece_reported(self):
        payload = ("Line with umlauts äöü %d\n" % i for i in range(120))
        raw = "".join(payload).encode("utf-8")
        lines = _make_log_lines_for_payload(
            "20261225-191000-42", "app-log", raw, chunk_size=80,
        )
        self.assertGreaterEqual(len(lines), 4)
        # Drop piece 2 (index 1)
        dropped = lines[:1] + lines[2:]
        runs, _ = imac_log.parse_log_lines(dropped)
        item = runs["20261225-191000-42"]["app-log"]
        text, err = item.decode()
        self.assertIsNone(text)
        self.assertIn("missing piece(s) 2 of %d" % len(lines), err)

    def test_latest_run_follows_log_order_not_imac_clock(self):
        # Simulate iMac PRAM clock reset to 1970 on the second (newer) run.
        first = _make_log_lines_for_payload(
            "20261225-190000-10", "build", b"older run\n",
        )
        second = _make_log_lines_for_payload(
            "19700101-000012-20", "build", b"newer run despite dead pram\n",
        )
        runs, _ = imac_log.parse_log_lines(first + second)
        ordered = imac_log.ordered_run_ids(runs)
        self.assertEqual(ordered, ["20261225-190000-10", "19700101-000012-20"])

    def test_reads_gzipped_local_log_and_rejects_bad_ssh_host(self):
        tmp = tempfile.mkdtemp(prefix="g4loggz.")
        try:
            gz_path = os.path.join(tmp, "g4music-access.log.2.gz")
            lines = _make_log_lines_for_payload(
                "20261225-180000-11", "build", b"from rotated gz log\n",
            )
            with gzip.open(gz_path, "wt", encoding="utf-8") as fh:
                fh.writelines(lines)
            res = subprocess.run(
                [IMAC_LOG, "--file", gz_path, "--name", "build", "--raw"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr)
            self.assertEqual(res.stdout, "from rotated gz log\n")

            with self.assertRaises(ValueError):
                imac_log._fetch_ssh_lines("-oProxyCommand=evil")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


class TestG4BuildAndReturnPath(unittest.TestCase):
    """End-to-end tests of g4build.sh talking to a local nginx-style server."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="g4b0test.")
        self.log_path = os.path.join(self.tmp, "g4music-access.log")
        open(self.log_path, "w", encoding="utf-8").close()
        self.srv = _NginxLogServer(self.log_path).start()

    def tearDown(self):
        self.srv.close()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _run_g4build(self, args, extra_env=None):
        env = os.environ.copy()
        env["PI_BASE"] = self.srv.base_url
        env["NO_LAUNCH"] = "1"
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["/bin/sh", G4BUILD] + list(args),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=env,
        )

    def _run_imac_log(self, args):
        return subprocess.run(
            [IMAC_LOG, "--file", self.log_path] + list(args),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
        )

    def test_n4_100kb_with_umlauts_roundtrip_and_missing_piece(self):
        # Generate >110 KB of varied UTF-8 text with umlauts so gzip output
        # spans many chunks even at the default 3800-char piece size.
        lines = []
        state = 0x12345678
        words = [
            "Ärger", "Öffnung", "Übung", "Straße", "München", "Größe",
            "G4Music", "QTMovie", "prepare", "ready", "loading", "cached",
        ]
        while len("".join(lines).encode("utf-8")) < 110 * 1024:
            state = (1103515245 * state + 12345) & 0x7FFFFFFF
            w1 = words[state % len(words)]
            w2 = words[(state >> 7) % len(words)]
            lines.append("row=%05d\t%s/%s\thex=%08x\täöüÄÖÜß\n" % (
                len(lines), w1, w2, state,
            ))
        expected = "".join(lines)
        self.assertGreater(len(expected.encode("utf-8")), 100 * 1024)

        app_log = os.path.join(self.tmp, "G4Music.log")
        with open(app_log, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(expected)

        res = self._run_g4build(
            ["log"],
            extra_env={
                "APP_LOG": app_log,
                "CRASH_DIR": os.path.join(self.tmp, "NoCrashes"),
                "PS_CMD": "printf 'PID RSS VSZ %%CPU %%MEM TIME COMMAND\\n123 18432 245000 1.2 2.4 0:15 /Applications/G4 Music.app/Contents/MacOS/G4Music\\n'",
                "RUN_ID": "20261225-201500-100",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("LOG OK", res.stdout)

        # Verify every single request path stayed under 4,000 characters
        # and produced multiple pieces for app-log.
        app_reqs = [p for p in self.srv.requests if "/app-log/" in p]
        self.assertGreaterEqual(len(app_reqs), 5, "expected multiple chunks for >100 KB")
        for req_path in self.srv.requests:
            self.assertLessEqual(len(req_path), 4000)

        # Reassemble via tools/imac-log --raw and verify exact byte-for-byte match
        read_res = self._run_imac_log(["--name", "app-log", "--raw"])
        self.assertEqual(read_res.returncode, 0, msg=read_res.stderr)
        self.assertEqual(read_res.stdout, expected)

        # Also test --out writes exact UTF-8 file
        out_path = os.path.join(self.tmp, "out", "recovered.log")
        out_res = self._run_imac_log(["--name", "app-log", "--out", out_path])
        self.assertEqual(out_res.returncode, 0, msg=out_res.stderr)
        with open(out_path, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), expected)

        # Also verify ps line was captured
        ps_res = self._run_imac_log(["--name", "ps", "--raw"])
        self.assertEqual(ps_res.returncode, 0, msg=ps_res.stderr)
        self.assertIn("18432", ps_res.stdout)
        self.assertIn("G4 Music.app", ps_res.stdout)

        # Now delete piece #2 of app-log from a copy of the nginx log and verify
        # missing piece is reported and --out refuses to write corrupt output.
        broken_log = os.path.join(self.tmp, "broken-access.log")
        with open(self.log_path, "r", encoding="utf-8") as fh:
            log_lines = fh.readlines()
        kept = [ln for ln in log_lines if "/app-log/2-" not in ln]
        self.assertEqual(len(kept), len(log_lines) - 1)
        with open(broken_log, "w", encoding="utf-8") as fh:
            fh.writelines(kept)

        bad_out = os.path.join(self.tmp, "should-not-exist.log")
        miss_res = subprocess.run(
            [IMAC_LOG, "--file", broken_log, "--name", "app-log", "--out", bad_out],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        )
        self.assertNotEqual(miss_res.returncode, 0)
        self.assertIn("missing piece(s) 2 of", miss_res.stderr)
        self.assertFalse(os.path.exists(bad_out))

        list_res = subprocess.run(
            [IMAC_LOG, "--file", broken_log, "--list"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(list_res.returncode, 0)
        self.assertIn("INCOMPLETE (missing: 2)", list_res.stdout)

    def test_n4_build_ok_and_failed_build_keeps_old_app(self):
        drop_dir = os.path.join(self.tmp, "Drop")
        apps_dir = os.path.join(self.tmp, "Applications")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)

        # 1) Good app v0.1.0 (with broken file under app/tests/ that must be ignored!)
        good_src = os.path.join(self.tmp, "good", "app")
        os.makedirs(os.path.join(good_src, "tests"))
        with open(os.path.join(good_src, "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("0.1.0\n")
        with open(os.path.join(good_src, "Info.plist"), "w", encoding="utf-8") as fh:
            fh.write(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>\n'
                '<key>CFBundleExecutable</key><string>G4Music</string>\n'
                '<key>CFBundleVersion</key><string>@VERSION@</string>\n'
                '</dict></plist>\n'
            )
        with open(os.path.join(good_src, "main.c"), "w", encoding="utf-8") as fh:
            fh.write('#include <stdio.h>\nint main(void){ puts("G4_V010_OK"); return 0; }\n')
        with open(os.path.join(good_src, "tests", "macbook_only.m"), "w", encoding="utf-8") as fh:
            fh.write("#error tests directory must never be compiled by g4build.sh\n")

        _zip_dir(good_src, os.path.join(drop_dir, "app.zip"))

        # Default build does NOT send compiler output to Pi (opt-in)
        ok_res = self._run_g4build(
            [],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "cc",
                "FRAMEWORKS": "none",
                "RUN_ID": "20261225-202000-199",
            },
        )
        self.assertEqual(ok_res.returncode, 0, msg=ok_res.stderr + ok_res.stdout)
        self.assertIn("0.1.0", ok_res.stdout)
        self.assertIn("BUILD OK", ok_res.stdout)
        self.assertEqual(self.srv.requests, [], "build log must be opt-in")

        # Opt-in --send-log uploads compiler output to Pi
        ok_res_log = self._run_g4build(
            ["--send-log"],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "cc",
                "FRAMEWORKS": "none",
                "RUN_ID": "20261225-202000-200",
            },
        )
        self.assertEqual(ok_res_log.returncode, 0, msg=ok_res_log.stderr + ok_res_log.stdout)

        installed_bin = os.path.join(apps_dir, "G4 Music.app", "Contents", "MacOS", "G4Music")
        self.assertTrue(os.path.isfile(installed_bin))
        run_bin = subprocess.run([installed_bin], stdout=subprocess.PIPE, text=True, check=True)
        self.assertEqual(run_bin.stdout.strip(), "G4_V010_OK")

        # Put a sentinel file in the installed bundle to confirm replacement did not happen on failure
        sentinel = os.path.join(apps_dir, "G4 Music.app", "Contents", "Resources", "sentinel.txt")
        with open(sentinel, "w", encoding="utf-8") as fh:
            fh.write("keep-me\n")

        # Verify build log arrived at Pi
        log_ok = self._run_imac_log(["--run", "20261225-202000-200", "--name", "build", "--raw"])
        self.assertEqual(log_ok.returncode, 0, msg=log_ok.stderr)
        self.assertIn("version: 0.1.0", log_ok.stdout)
        self.assertIn("exit_status: 0", log_ok.stdout)

        # 2) Broken app v0.2.0 with >15 distinct compile errors
        bad_src = os.path.join(self.tmp, "bad", "app")
        os.makedirs(bad_src)
        with open(os.path.join(bad_src, "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("0.2.0\n")
        err_body = "\n".join("int x%d = undeclared_symbol_%d;" % (i, i) for i in range(18))
        with open(os.path.join(bad_src, "main.c"), "w", encoding="utf-8") as fh:
            fh.write("int main(void) {\n%s\nreturn 0;\n}\n" % err_body)

        _zip_dir(bad_src, os.path.join(drop_dir, "app.zip"))

        fail_res = self._run_g4build(
            ["--send-log"],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "cc",
                "FRAMEWORKS": "none",
                "RUN_ID": "20261225-202100-201",
            },
        )
        self.assertNotEqual(fail_res.returncode, 0)
        self.assertIn("0.2.0", fail_res.stdout)
        self.assertIn("BUILD FAILED", fail_res.stdout)

        # First 10 errors shown on screen (not all 18)
        error_lines_shown = [
            ln for ln in fail_res.stdout.splitlines() if "error:" in ln.lower()
        ]
        self.assertGreater(len(error_lines_shown), 0)
        self.assertLessEqual(len(error_lines_shown), 10)

        # Old app v0.1.0 MUST still be intact and runnable!
        self.assertTrue(os.path.isfile(sentinel))
        run_old = subprocess.run([installed_bin], stdout=subprocess.PIPE, text=True, check=True)
        self.assertEqual(run_old.stdout.strip(), "G4_V010_OK")

        # Verify real compile errors are shown even if warnings mention 'error:'
        warn_src = os.path.join(self.tmp, "warn_bad", "app")
        os.makedirs(warn_src)
        with open(os.path.join(warn_src, "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("0.2.1\n")
        fake_cc = os.path.join(self.tmp, "fake_cc.sh")
        with open(fake_cc, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "for i in 1 2 3 4 5 6 7 8 9 10 11 12; do\n"
                "  echo \"Player.m:$i: warning: 'movieWithURL:error:' is deprecated\" >&2\n"
                "done\n"
                "echo \"Player.m:99: error: REAL_COMPILE_FAILURE\" >&2\n"
                "exit 1\n"
            )
        os.chmod(fake_cc, 0o755)
        with open(os.path.join(warn_src, "main.c"), "w", encoding="utf-8") as fh:
            fh.write("int main(void){return 0;}\n")
        _zip_dir(warn_src, os.path.join(drop_dir, "app.zip"))
        warn_res = self._run_g4build(
            [],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": fake_cc,
                "FRAMEWORKS": "none",
                "RUN_ID": "20261225-202200-202",
            },
        )
        self.assertNotEqual(warn_res.returncode, 0)
        self.assertIn("REAL_COMPILE_FAILURE", warn_res.stdout)
        self.assertNotIn("movieWithURL:error:", warn_res.stdout)

        # Full compiler output MUST have reached the Pi log (including error #17)
        log_fail = self._run_imac_log(["--run", "20261225-202100-201", "--name", "build", "--raw"])
        self.assertEqual(log_fail.returncode, 0, msg=log_fail.stderr)
        self.assertIn("version: 0.2.0", log_fail.stdout)
        self.assertIn("undeclared_symbol_0", log_fail.stdout)
        self.assertIn("undeclared_symbol_17", log_fail.stdout)
        self.assertNotIn("exit_status: 0\n", log_fail.stdout)

    def test_probe_collects_header_words_across_symlinks_and_macroman(self):
        # Mimic Tiger framework layout: Headers is a symlink to Versions/A/Headers
        real_hdrs = os.path.join(self.tmp, "Fake.framework", "Versions", "A", "Headers")
        os.makedirs(real_hdrs)
        hdr_link = os.path.join(self.tmp, "Fake.framework", "Headers")
        os.symlink("Versions/A/Headers", hdr_link)

        # Include MacRoman copyright byte 0xA9 (non-UTF-8!) as found in Apple 10.4 headers
        with open(os.path.join(real_hdrs, "NSExample.h"), "wb") as fh:
            fh.write(
                b"/* Copyright \xa9 2005 Apple Computer */\n"
                b"@interface NSExample : NSObject\n"
                b"- (void)setStringValue:(NSString *)aString;\n"
                b"#define kMaxItems 1040\n"
                b"extern OSStatus UpdateSystemActivity(UInt8 activity);\n"
                b"@end\n"
            )

        extra_file = os.path.join(self.tmp, "Movies.h")
        with open(extra_file, "w", encoding="utf-8") as fh:
            fh.write("extern void MoviesTask(void *m, long maxMs);\n")

        res = self._run_g4build(
            ["probe"],
            extra_env={
                "HEADER_DIRS": "%s:%s" % (hdr_link, extra_file),
                "RUN_ID": "20261225-203000-300",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("PROBE OK", res.stdout)

        info_res = self._run_imac_log(["--name", "probe-info", "--raw"])
        self.assertEqual(info_res.returncode, 0, msg=info_res.stderr)
        self.assertIn("G4 Music Tiger probe", info_res.stdout)
        self.assertIn("--- gcc ---", info_res.stdout)
        self.assertIn("--- QuickTime / QTKit ---", info_res.stdout)
        self.assertIn("total headers: 2", info_res.stdout)

        words_res = self._run_imac_log(["--name", "tiger-words", "--raw"])
        self.assertEqual(words_res.returncode, 0, msg=words_res.stderr)
        words = set(words_res.stdout.splitlines())
        for expected_word in [
            "NSExample", "NSObject", "setStringValue", "NSString",
            "kMaxItems", "UpdateSystemActivity", "MoviesTask",
        ]:
            self.assertIn(expected_word, words)
        # Pure numbers must not be in the word list
        self.assertNotIn("1040", words)
        self.assertNotIn("2005", words)

    def test_log_sends_crash_tail_only_and_handles_missing_files(self):
        crash_dir = os.path.join(self.tmp, "CrashReporter")
        os.makedirs(crash_dir)
        crash_file = os.path.join(crash_dir, "G4 Music.crash.log")
        with open(crash_file, "w", encoding="utf-8") as fh:
            for i in range(1, 301):
                fh.write("crash line %03d\n" % i)

        res = self._run_g4build(
            ["log"],
            extra_env={
                "APP_LOG": os.path.join(self.tmp, "missing.log"),
                "CRASH_DIR": crash_dir,
                "CRASH_LINES": "50",
                "PS_CMD": "printf 'PID RSS VSZ %%CPU %%MEM TIME COMMAND\\n'",
                "RUN_ID": "20261225-204000-400",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)

        app_res = self._run_imac_log(["--name", "app-log", "--raw"])
        self.assertEqual(app_res.returncode, 0)
        self.assertIn("no app log", app_res.stdout)

        crash_res = self._run_imac_log(["--name", "crash-log", "--raw"])
        self.assertEqual(crash_res.returncode, 0)
        self.assertNotIn("crash line 001", crash_res.stdout)
        self.assertIn("crash line 251", crash_res.stdout)
        self.assertIn("crash line 300", crash_res.stdout)

        ps_res = self._run_imac_log(["--name", "ps", "--raw"])
        self.assertEqual(ps_res.returncode, 0)
        self.assertIn("not running", ps_res.stdout)

    def test_g4build_rejects_unknown_subcommands(self):
        res = self._run_g4build(["/etc/passwd"])
        self.assertEqual(res.returncode, 2)
        self.assertEqual(self.srv.requests, [])

    def test_build_objc_with_spaced_executable_and_http_414_handling(self):
        if sys.platform != "darwin" or shutil.which("clang") is None:
            self.skipTest("macOS clang/Cocoa not available")
        drop_dir = os.path.join(self.tmp, "DropObjC")
        apps_dir = os.path.join(self.tmp, "AppsObjC")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)

        src = os.path.join(self.tmp, "objc_app", "app")
        os.makedirs(src)
        with open(os.path.join(src, "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("0.3.0\n")
        with open(os.path.join(src, "Info.plist"), "w", encoding="utf-8") as fh:
            fh.write(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>\n'
                '<key>CFBundleExecutable</key>\n'
                '<string>G4 Music</string>\n'
                '</dict></plist>\n'
            )
        with open(os.path.join(src, "main.m"), "w", encoding="utf-8") as fh:
            fh.write(
                '#import <Foundation/Foundation.h>\n'
                '#include <stdio.h>\n'
                'int main(void) {\n'
                '  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];\n'
                '  NSString *s = [NSString stringWithUTF8String:"OBJC_OK"];\n'
                '  puts([s UTF8String]);\n'
                '  [pool release];\n'
                '  return 0;\n'
                '}\n'
            )
        _zip_dir(src, os.path.join(drop_dir, "app.zip"))

        res = self._run_g4build(
            [],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "clang",
                "FRAMEWORKS": "-framework Foundation",
                "RUN_ID": "20261225-204500-500",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("BUILD OK (version 0.3.0)", res.stdout)

        exe = os.path.join(apps_dir, "G4 Music.app", "Contents", "MacOS", "G4 Music")
        self.assertTrue(os.path.isfile(exe))
        out = subprocess.run([exe], stdout=subprocess.PIPE, text=True, check=True)
        self.assertEqual(out.stdout.strip(), "OBJC_OK")

        # Also verify a server returning HTTP 414 causes `log` to fail loudly
        srv414 = _NginxLogServer(
            os.path.join(self.tmp, "414.log"), status_code=414,
        ).start()
        try:
            r414 = self._run_g4build(
                ["log"],
                extra_env={
                    "PI_BASE": srv414.base_url,
                    "APP_LOG": os.path.join(self.tmp, "missing.log"),
                    "CRASH_DIR": os.path.join(self.tmp, "missing-crashes"),
                    "PS_CMD": "printf 'PID COMMAND\\n'",
                },
            )
            self.assertNotEqual(r414.returncode, 0)
            self.assertIn("unexpected HTTP 414", r414.stderr)
        finally:
            srv414.close()

    def test_g4build_builds_real_app_folder_zip(self):
        """Verify tools/imac/g4build.sh unpacks and builds the real app/ folder."""
        if sys.platform != "darwin" or shutil.which("clang") is None:
            self.skipTest("macOS clang/Cocoa not available")
        app_dir = os.path.join(ROOT, "app")
        tests_dir = os.path.join(app_dir, "tests")
        with open(os.path.join(app_dir, "VERSION"), "r", encoding="utf-8") as fh:
            expected_ver = fh.read().strip()
        drop_dir = os.path.join(self.tmp, "DropRealApp")
        apps_dir = os.path.join(self.tmp, "AppsRealApp")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)

        _zip_dir(app_dir, os.path.join(drop_dir, "app.zip"))

        res = self._run_g4build(
            ["--send-log"],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "clang",
                "CFLAGS": "-O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -fno-objc-arc -I%s" % tests_dir,
                "FRAMEWORKS": "%s -framework Cocoa -framework CoreServices" % os.path.join(tests_dir, "FakeQTKit.m"),
                "RUN_ID": "20261225-205000-600",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("BUILD OK (version %s)" % expected_ver, res.stdout)

        bundle = os.path.join(apps_dir, "G4 Music.app")
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "MacOS", "G4Music")))
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "Resources", "G4Music.icns")))
        with open(os.path.join(bundle, "Contents", "Info.plist"), "r", encoding="utf-8") as fh:
            plist_text = fh.read()
        self.assertIn("<string>%s</string>" % expected_ver, plist_text)
        self.assertIn("<key>CFBundleIconFile</key>", plist_text)
        self.assertIn("<string>G4Music.icns</string>", plist_text)
        self.assertNotIn("@VERSION@", plist_text)

        log_res = self._run_imac_log(["--run", "20261225-205000-600", "--name", "build", "--raw"])
        self.assertEqual(log_res.returncode, 0, msg=log_res.stderr)
        self.assertIn("version: %s" % expected_ver, log_res.stdout)
        self.assertIn("exit_status: 0", log_res.stdout)

    def test_g4build_video_builds_real_video_app_from_same_zip(self):
        """Verify sh g4build.sh video checks MPlayer SHA-1, unpacks, and builds G4 Video.app."""
        if sys.platform != "darwin" or shutil.which("clang") is None:
            self.skipTest("macOS clang/Cocoa not available")
        import hashlib
        app_dir = os.path.join(ROOT, "app")
        fake_pv_m = os.path.join(app_dir, "tests", "FakePictureView.m")

        drop_dir = os.path.join(self.tmp, "DropRealVideo")
        apps_dir = os.path.join(self.tmp, "AppsRealVideo")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)

        app_zip = os.path.join(drop_dir, "app.zip")
        with zipfile.ZipFile(app_zip, "w", zipfile.ZIP_DEFLATED) as zf:
            for root_d, _dirs, files in os.walk(app_dir):
                rel_d = os.path.relpath(root_d, os.path.dirname(app_dir))
                if rel_d.startswith(os.path.join("app", "tests")):
                    continue
                for fn in files:
                    full = os.path.join(root_d, fn)
                    zf.write(full, os.path.join(rel_d, fn))

        # Create a test mplayer binary and zip (verifying binary SHA-1)
        mp_bytes = b"#!/bin/sh\nexit 0\n"
        mp_bin_sha1 = hashlib.sha1(mp_bytes).hexdigest()
        mp_zip = os.path.join(drop_dir, "mplayer.app.zip")
        with zipfile.ZipFile(mp_zip, "w", zipfile.ZIP_DEFLATED) as zf:
            zi = zipfile.ZipInfo("mplayer.app/Contents/MacOS/mplayer")
            zi.external_attr = (0o100755) << 16
            zf.writestr(zi, mp_bytes)

        with open(os.path.join(app_dir, "video", "VERSION"), "r", encoding="utf-8") as fh:
            expected_ver = fh.read().strip()

        base_env = {
            "DROP_DIR": drop_dir,
            "APPS_DIR": apps_dir,
            "CC": "clang",
            "CFLAGS": "-O2 -Wall -Wno-deprecated-declarations -fno-objc-arc -DG4_FAKE_PICTURE_VIEW",
            "FRAMEWORKS": "-framework Cocoa -framework Carbon -framework CoreServices",
            "PICTURE_VIEW_SRC": fake_pv_m,
            "MPLAYER_ZIP": mp_zip,
            "MPLAYER_BIN_SHA1": mp_bin_sha1,
            "NO_LAUNCH": "1",
        }

        res = self._run_g4build(
            ["--send-log", "video"],
            extra_env=dict(base_env, RUN_ID="20261227-110000-701"),
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("BUILD OK", res.stdout)
        bundle = os.path.join(apps_dir, "G4 Video.app")
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "MacOS", "G4Video")))
        bundled_mp = os.path.join(
            bundle, "Contents", "Resources", "mplayer.app", "Contents", "MacOS", "mplayer")
        self.assertTrue(os.path.isfile(bundled_mp))
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "Resources", "G4Video.icns")))
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "Resources", "GPL-2.0.txt")))
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "Resources", "README-MPlayer.txt")))
        with open(os.path.join(bundle, "Contents", "Info.plist"), "r", encoding="utf-8") as fh:
            plist_text = fh.read()
        self.assertIn("<string>%s</string>" % expected_ver, plist_text)
        self.assertIn("<string>G4Video.icns</string>", plist_text)
        self.assertNotIn("@VERSION@", plist_text)

        log_res = self._run_imac_log(["--run", "20261227-110000-701", "--name", "video-build", "--raw"])
        self.assertEqual(log_res.returncode, 0, msg=log_res.stderr)
        self.assertIn("version: %s" % expected_ver, log_res.stdout)
        self.assertIn("exit_status: 0", log_res.stdout)

        # Damaged MPlayer DMG (wrong SHA-1) is refused and leaves the installed app untouched!
        marker = os.path.join(bundle, "Contents", "Resources", "keep-marker.txt")
        with open(marker, "w", encoding="utf-8") as fh:
            fh.write("installed-ok\n")
        bad_dmg = os.path.join(drop_dir, "MPlayer-OSX-Extended_rev8.dmg")
        with open(bad_dmg, "wb") as fh:
            fh.write(b"corrupt-dmg-payload")
        dmg_env = dict(base_env, MPLAYER_ZIP="", MPLAYER_DMG=bad_dmg, RUN_ID="20261227-110000-702")
        res_bad = self._run_g4build(["video"], extra_env=dmg_env)
        self.assertNotEqual(res_bad.returncode, 0)
        self.assertIn("SHA-1 mismatch", res_bad.stderr)
        self.assertTrue(os.path.isfile(marker), "installed app must stay untouched on damaged dmg")
        os.remove(bad_dmg)

        # When dmg is absent, reuses verified MPlayer from installed G4 Video.app!
        res_reuse = self._run_g4build(
            ["video"],
            extra_env=dict(base_env, MPLAYER_ZIP="", RUN_ID="20261227-110000-703"),
        )
        self.assertEqual(res_reuse.returncode, 0, msg=res_reuse.stderr + res_reuse.stdout)
        self.assertTrue(os.path.isfile(bundled_mp))

        # When both dmg AND installed MPlayer are missing, refuses cleanly!
        shutil.rmtree(bundle)
        res_miss = self._run_g4build(
            ["video"],
            extra_env=dict(base_env, MPLAYER_ZIP="", RUN_ID="20261227-110000-704"),
        )
        self.assertNotEqual(res_miss.returncode, 0)
        self.assertIn("missing MPlayer", res_miss.stderr)
        self.assertFalse(os.path.exists(bundle))

    def test_video_dmg_checksum_and_damaged_dmg_keeps_installed_app(self):
        """Offline test (also on Linux): g4build video extracts mplayer from dmg,
        verifies both DMG SHA-1 and mplayer binary SHA-1, and refuses damaged dmg."""
        import hashlib
        drop_dir = os.path.join(self.tmp, "DropDmgMock")
        apps_dir = os.path.join(self.tmp, "AppsDmgMock")
        fake_bin = os.path.join(self.tmp, "fakebin")
        src_root = os.path.join(self.tmp, "srcmock", "app")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)
        os.makedirs(fake_bin)
        os.makedirs(os.path.join(src_root, "video"))

        with open(os.path.join(src_root, "video", "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.0\n")
        with open(os.path.join(src_root, "video", "main.c"), "w", encoding="utf-8") as fh:
            fh.write("int main(void) { return 0; }\n")
        _zip_dir(src_root, os.path.join(drop_dir, "app.zip"))

        mp_bytes = b"#!/bin/sh\necho fake-mplayer\n"
        mp_bin_sha1 = hashlib.sha1(mp_bytes).hexdigest()
        dmg_path = os.path.join(drop_dir, "MPlayer-OSX-Extended_rev8.dmg")
        with open(dmg_path, "wb") as fh:
            fh.write(b"FAKE-DMG-CONTENT-FOR-OFFLINE-TEST")
        dmg_sha1 = hashlib.sha1(b"FAKE-DMG-CONTENT-FOR-OFFLINE-TEST").hexdigest()

        # Mock hdiutil populates the requested mountpoint with MPlayer OSX Extended structure
        mp_payload_file = os.path.join(self.tmp, "fake-mplayer-bin")
        with open(mp_payload_file, "wb") as fh:
            fh.write(mp_bytes)
        fake_hdiutil = os.path.join(fake_bin, "hdiutil")
        with open(fake_hdiutil, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "if [ \"$1\" = attach ]; then\n"
                "  while [ $# -gt 0 ]; do\n"
                "    if [ \"$1\" = -mountpoint ]; then mnt=$2; shift 2; else shift; fi\n"
                "  done\n"
                "  mkdir -p \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS\"\n"
                "  cp %r \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS/mplayer\"\n"
                "  chmod 0755 \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS/mplayer\"\n"
                "  exit 0\n"
                "fi\n"
                "exit 0\n" % mp_payload_file
            )
        os.chmod(fake_hdiutil, 0o755)

        base_env = {
            "PATH": fake_bin + os.pathsep + os.environ.get("PATH", ""),
            "DROP_DIR": drop_dir,
            "APPS_DIR": apps_dir,
            "CC": "cc",
            "FRAMEWORKS": "none",
            "MPLAYER_DMG": dmg_path,
            "MPLAYER_DMG_SHA1": dmg_sha1,
            "MPLAYER_BIN_SHA1": mp_bin_sha1,
            "NO_LAUNCH": "1",
        }

        res = self._run_g4build(["video"], extra_env=base_env)
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("BUILD OK", res.stdout)
        bundle = os.path.join(apps_dir, "G4 Video.app")
        self.assertTrue(os.path.isfile(
            os.path.join(bundle, "Contents", "Resources", "mplayer.app", "Contents", "MacOS", "mplayer")))

        # Put sentinel inside installed app and corrupt the DMG -> refused, installed app survives
        sentinel = os.path.join(bundle, "Contents", "Resources", "survive.txt")
        with open(sentinel, "w", encoding="utf-8") as fh:
            fh.write("ok\n")
        with open(dmg_path, "wb") as fh:
            fh.write(b"CORRUPTED-DMG")
        res_bad = self._run_g4build(["video"], extra_env=base_env)
        self.assertNotEqual(res_bad.returncode, 0)
        self.assertIn("DMG SHA-1 mismatch", res_bad.stderr)
        self.assertTrue(os.path.isfile(sentinel))

        # Valid DMG SHA-1 but tampered binary inside -> refused, installed app survives
        with open(dmg_path, "wb") as fh:
            fh.write(b"FAKE-DMG-CONTENT-FOR-OFFLINE-TEST")
        with open(mp_payload_file, "wb") as fh:
            fh.write(b"#!/bin/sh\necho tampered\n")
        res_bad_bin = self._run_g4build(["video"], extra_env=base_env)
        self.assertNotEqual(res_bad_bin.returncode, 0)
        self.assertIn("binary SHA-1 mismatch", res_bad_bin.stderr)
        self.assertTrue(os.path.isfile(sentinel))

    def test_no_mplayer_binary_in_git_and_default_sha1_pinned(self):
        with open(G4BUILD, "r", encoding="utf-8") as fh:
            text = fh.read()
        self.assertIn("a1947ea2d967f80d2eafd73c716a07db492a9e45", text)
        self.assertIn("bffa601652dbc6cb9958a5d7ff16e900e1c72c0e", text)
        if shutil.which("git") and os.path.isdir(os.path.join(ROOT, ".git")):
            p = subprocess.run(
                ["git", "-c", "safe.directory=" + ROOT, "-C", ROOT, "ls-files"],   # CI containers own the checkout differently
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertEqual(p.returncode, 0)
            tracked = p.stdout.splitlines()
            for f in tracked:
                base = os.path.basename(f).lower()
                self.assertNotEqual(base, "mplayer")
                self.assertNotEqual(base, "mplayer.app.zip")
                self.assertFalse(base.endswith(".dmg"))
                self.assertFalse(f.lower().endswith(".app/contents/macos/mplayer"))

    def test_g4build_dmg_creates_clean_hfs_dmg(self):
        """Verify sh g4build.sh dmg packs only G4 Music.app and /Applications symlink."""
        if shutil.which("hdiutil") is None or shutil.which("ditto") is None:
            self.skipTest("hdiutil/ditto not available")

        apps_dir = os.path.join(self.tmp, "Applications")
        dmg_dir = os.path.join(self.tmp, "Desktop")
        app_bundle = os.path.join(apps_dir, "G4 Music.app")
        os.makedirs(os.path.join(app_bundle, "Contents", "MacOS"))
        os.makedirs(os.path.join(app_bundle, "Contents", "Resources"))
        os.makedirs(dmg_dir)

        with open(os.path.join(app_bundle, "Contents", "Info.plist"), "w", encoding="utf-8") as fh:
            fh.write(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>\n'
                '<key>CFBundleExecutable</key><string>G4Music</string>\n'
                '<key>CFBundleShortVersionString</key><string>1.0</string>\n'
                '</dict></plist>\n'
            )
        with open(os.path.join(app_bundle, "Contents", "Resources", "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.0\n")
        shutil.copy2(
            os.path.join(ROOT, "app", "G4Music.icns"),
            os.path.join(app_bundle, "Contents", "Resources", "G4Music.icns"),
        )
        exe = os.path.join(app_bundle, "Contents", "MacOS", "G4Music")
        with open(exe, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\necho ok\n")
        os.chmod(exe, 0o755)
        # Drop a stray .DS_Store inside bundle to verify dmg strips it
        with open(os.path.join(app_bundle, ".DS_Store"), "wb") as fh:
            fh.write(b"junk")

        res = self._run_g4build(
            ["dmg"],
            extra_env={
                "APPS_DIR": apps_dir,
                "DMG_DIR": dmg_dir,
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        dmg_path = os.path.join(dmg_dir, "G4 Music 1.0.dmg")
        self.assertTrue(os.path.isfile(dmg_path), msg=res.stdout + res.stderr)
        self.assertIn("DMG OK:", res.stdout)
        # dmg must never upload anything to the Pi
        self.assertEqual(self.srv.requests, [])

        # Mount read-only and verify contents
        mnt = os.path.join(self.tmp, "mnt")
        os.makedirs(mnt)
        attached = False
        try:
            att = subprocess.run(
                ["hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mnt, dmg_path],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            self.assertEqual(att.returncode, 0, msg=att.stderr)
            attached = True

            entries = [e for e in os.listdir(mnt) if not e.startswith(".")]
            self.assertEqual(sorted(entries), ["Applications", "G4 Music.app"])
            app_link = os.path.join(mnt, "Applications")
            self.assertTrue(os.path.islink(app_link))
            self.assertEqual(os.readlink(app_link), "/Applications")
            self.assertTrue(os.path.isfile(os.path.join(mnt, "G4 Music.app", "Contents", "Resources", "G4Music.icns")))
            self.assertFalse(os.path.exists(os.path.join(mnt, "G4 Music.app", ".DS_Store")))
        finally:
            if attached:
                subprocess.run(
                    ["hdiutil", "detach", "-force", mnt],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                )

    def test_g4build_dmg_video_creates_clean_hfs_dmg(self):
        """Verify sh g4build.sh dmg-video packs G4 Video.app, Applications link, GPL, and note."""
        if shutil.which("hdiutil") is None or shutil.which("ditto") is None:
            self.skipTest("hdiutil/ditto not available")

        apps_dir = os.path.join(self.tmp, "ApplicationsVideo")
        dmg_dir = os.path.join(self.tmp, "DesktopVideo")
        app_bundle = os.path.join(apps_dir, "G4 Video.app")
        mp_dir = os.path.join(app_bundle, "Contents", "Resources", "mplayer.app", "Contents", "MacOS")
        os.makedirs(os.path.join(app_bundle, "Contents", "MacOS"))
        os.makedirs(mp_dir)
        os.makedirs(dmg_dir)

        with open(os.path.join(app_bundle, "Contents", "Info.plist"), "w", encoding="utf-8") as fh:
            fh.write(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>\n'
                '<key>CFBundleExecutable</key><string>G4Video</string>\n'
                '<key>CFBundleIconFile</key><string>G4Video.icns</string>\n'
                '<key>CFBundleShortVersionString</key><string>1.0</string>\n'
                '</dict></plist>\n'
            )
        with open(os.path.join(app_bundle, "Contents", "Resources", "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.0\n")
        shutil.copy2(
            os.path.join(ROOT, "app", "video", "G4Video.icns"),
            os.path.join(app_bundle, "Contents", "Resources", "G4Video.icns"),
        )
        shutil.copy2(
            os.path.join(ROOT, "app", "video", "dist", "GPL-2.0.txt"),
            os.path.join(app_bundle, "Contents", "Resources", "GPL-2.0.txt"),
        )
        shutil.copy2(
            os.path.join(ROOT, "app", "video", "dist", "README-MPlayer.txt"),
            os.path.join(app_bundle, "Contents", "Resources", "README-MPlayer.txt"),
        )
        exe = os.path.join(app_bundle, "Contents", "MacOS", "G4Video")
        with open(exe, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\necho ok\n")
        os.chmod(exe, 0o755)
        with open(os.path.join(app_bundle, ".DS_Store"), "wb") as fh:
            fh.write(b"junk")

        # Must refuse if MPlayer binary is missing from the bundle
        res_nomp = self._run_g4build(
            ["dmg-video"],
            extra_env={"APPS_DIR": apps_dir, "DMG_DIR": dmg_dir},
        )
        self.assertNotEqual(res_nomp.returncode, 0)
        self.assertIn("MPlayer missing", res_nomp.stderr)

        # Add executable MPlayer stub inside bundle (mimicking built G4 Video.app)
        mp_exe = os.path.join(mp_dir, "mplayer")
        with open(mp_exe, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(mp_exe, 0o755)

        res = self._run_g4build(
            ["dmg-video"],
            extra_env={"APPS_DIR": apps_dir, "DMG_DIR": dmg_dir},
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        dmg_path = os.path.join(dmg_dir, "G4 Video 1.0.dmg")
        self.assertTrue(os.path.isfile(dmg_path), msg=res.stdout + res.stderr)
        self.assertIn("DMG OK:", res.stdout)
        self.assertIn("matching source code", res.stdout)
        self.assertEqual(self.srv.requests, [])

        mnt = os.path.join(self.tmp, "mnt-video")
        os.makedirs(mnt)
        attached = False
        try:
            att = subprocess.run(
                ["hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mnt, dmg_path],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            self.assertEqual(att.returncode, 0, msg=att.stderr)
            attached = True

            entries = [e for e in os.listdir(mnt) if not e.startswith(".")]
            self.assertEqual(
                sorted(entries),
                ["Applications", "G4 Video.app", "GPL-2.0.txt", "README-MPlayer.txt"],
            )
            app_link = os.path.join(mnt, "Applications")
            self.assertTrue(os.path.islink(app_link))
            self.assertEqual(os.readlink(app_link), "/Applications")
            self.assertTrue(os.path.isfile(os.path.join(mnt, "G4 Video.app", "Contents", "Resources", "G4Video.icns")))
            self.assertTrue(os.path.isfile(os.path.join(mnt, "G4 Video.app", "Contents", "Resources", "mplayer.app", "Contents", "MacOS", "mplayer")))
            self.assertFalse(os.path.exists(os.path.join(mnt, "G4 Video.app", ".DS_Store")))

            with open(os.path.join(ROOT, "app", "video", "dist", "GPL-2.0.txt"), "rb") as fh:
                expected_gpl = fh.read()
            with open(os.path.join(mnt, "GPL-2.0.txt"), "rb") as fh:
                self.assertEqual(fh.read(), expected_gpl)

            with open(os.path.join(mnt, "README-MPlayer.txt"), "r", encoding="utf-8") as fh:
                note = fh.read()
            self.assertIn("r28284", note)
            self.assertIn("a1947ea2d967f80d2eafd73c716a07db492a9e45", note)
            self.assertIn("bffa601652dbc6cb9958a5d7ff16e900e1c72c0e", note)
            self.assertIn("562480baa3d7a055064e7ba21554b3db744aae9cf7147cb37afcb095f015e52b", note)
            self.assertIn("code.google.com/archive/p/mplayerosxext", note)
            self.assertIn("mplayerhq.hu", note)
            self.assertIn("source", note.lower())
        finally:
            if attached:
                subprocess.run(
                    ["hdiutil", "detach", "-force", mnt],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                )

    def test_g4build_chat_builds_real_chat_app_from_same_zip(self):
        """Verify sh g4build.sh chat builds the real app/chat/ + app/Api.m bundle on macOS."""
        if sys.platform != "darwin" or shutil.which("clang") is None:
            self.skipTest("macOS clang/Cocoa not available")
        app_dir = os.path.join(ROOT, "app")
        chat_dir = os.path.join(app_dir, "chat")
        with open(os.path.join(chat_dir, "VERSION"), "r", encoding="utf-8") as fh:
            expected_ver = fh.read().strip()

        drop_dir = os.path.join(self.tmp, "DropRealChat")
        apps_dir = os.path.join(self.tmp, "AppsRealChat")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)

        app_zip = os.path.join(drop_dir, "app.zip")
        with zipfile.ZipFile(app_zip, "w", zipfile.ZIP_DEFLATED) as zf:
            for root_d, _dirs, files in os.walk(app_dir):
                rel_d = os.path.relpath(root_d, os.path.dirname(app_dir))
                if rel_d.startswith(os.path.join("app", "tests")):
                    continue
                for fn in files:
                    full = os.path.join(root_d, fn)
                    zf.write(full, os.path.join(rel_d, fn))

        res = self._run_g4build(
            ["--send-log", "chat"],
            extra_env={
                "DROP_DIR": drop_dir,
                "APPS_DIR": apps_dir,
                "CC": "clang",
                "CFLAGS": "-O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -fno-objc-arc",
                "RUN_ID": "20261230-101000-805",
            },
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("BUILD OK (version %s)" % expected_ver, res.stdout)

        bundle = os.path.join(apps_dir, "G4 Chat.app")
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "MacOS", "G4Chat")))
        self.assertTrue(os.path.isfile(os.path.join(bundle, "Contents", "Resources", "G4Chat.icns")))
        marbles_dir = os.path.join(bundle, "Contents", "Resources", "marbles")
        self.assertTrue(os.path.isdir(marbles_dir), "marbles directory must be bundled")
        bundled_marbles = sorted(f for f in os.listdir(marbles_dir) if f.endswith(".png"))
        self.assertEqual(len(bundled_marbles), 24, "all 24 marble strips must be bundled")
        self.assertIn("blue0.png", bundled_marbles)
        self.assertIn("silver2.png", bundled_marbles)
        with open(os.path.join(bundle, "Contents", "Info.plist"), "r", encoding="utf-8") as fh:
            plist_text = fh.read()
        self.assertIn("<string>%s</string>" % expected_ver, plist_text)
        self.assertIn("<string>G4Chat</string>", plist_text)
        self.assertNotIn("@VERSION@", plist_text)


    def test_g4build_release_imitation_tools_and_mplayer_guard(self):
        """S5: g4build.sh release builds 3 DMGs in temp folder, leaves installed apps
        untouched, writes SHA1SUMS.txt (with app.zip), and refuses if mplayer is inside."""
        drop_dir = os.path.join(self.tmp, "DropRel")
        apps_dir = os.path.join(self.tmp, "AppsRel")
        rel_dir = os.path.join(self.tmp, "OutRel")
        fake_bin = os.path.join(self.tmp, "FakeBinRel")
        src_root = os.path.join(self.tmp, "rel_src", "app")
        os.makedirs(drop_dir)
        os.makedirs(apps_dir)
        os.makedirs(fake_bin)

        # Sentinel installed app that must NOT be touched or replaced
        sentinel_app = os.path.join(apps_dir, "G4 Music.app")
        os.makedirs(sentinel_app)
        sentinel_file = os.path.join(sentinel_app, "sentinel.txt")
        with open(sentinel_file, "w", encoding="utf-8") as fh:
            fh.write("DO_NOT_TOUCH\n")

        # Fake hdiutil that packs the srcfolder as a zip so we can inspect contents on any OS
        fake_hdiutil = os.path.join(fake_bin, "hdiutil")
        with open(fake_hdiutil, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "set -e\n"
                "sub=$1; shift\n"
                "if [ \"$sub\" != \"create\" ]; then exit 0; fi\n"
                "src=\"\"; out=\"\"\n"
                "while [ $# -gt 0 ]; do\n"
                "  case \"$1\" in\n"
                "    -srcfolder) src=$2; shift 2 ;;\n"
                "    -volname|-fs|-format) shift 2 ;;\n"
                "    -ov) shift ;;\n"
                "    *) out=$1; shift ;;\n"
                "  esac\n"
                "done\n"
                "python3 -c 'import os,sys,zipfile; src,out=sys.argv[1],sys.argv[2]\n"
                "with zipfile.ZipFile(out,\"w\") as z:\n"
                " for r,ds,fs in os.walk(src):\n"
                "  for d in ds:\n"
                "   p=os.path.join(r,d)\n"
                "   if os.path.islink(p): z.writestr(os.path.relpath(p,src)+\".symlink\", os.readlink(p))\n"
                "  for f in fs:\n"
                "   p=os.path.join(r,f)\n"
                "   if os.path.islink(p): z.writestr(os.path.relpath(p,src)+\".symlink\", os.readlink(p))\n"
                "   else: z.write(p, os.path.relpath(p,src))\n"
                "' \"$src\" \"$out\"\n"
            )
        os.chmod(fake_hdiutil, 0o755)

        # Fake ditto (cross-platform cp -R) and fake open/killall that fail if called!
        for forbidden in ("open", "killall"):
            fp = os.path.join(fake_bin, forbidden)
            with open(fp, "w", encoding="utf-8") as fh:
                fh.write("#!/bin/sh\necho 'FORBIDDEN CALL: %s' >&2\nexit 99\n" % forbidden)
            os.chmod(fp, 0o755)

        fake_ditto = os.path.join(fake_bin, "ditto")
        with open(fake_ditto, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\ncp -R \"$1\" \"$2\"\n")
        os.chmod(fake_ditto, 0o755)

        # Minimal app tree with Music, Video, Chat, GPL-2.0.txt, get-mplayer.sh
        os.makedirs(os.path.join(src_root, "video", "dist"))
        os.makedirs(os.path.join(src_root, "video", "Resources"))
        os.makedirs(os.path.join(src_root, "chat", "marbles"))
        with open(os.path.join(src_root, "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.1.1\n")
        with open(os.path.join(src_root, "video", "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.1.0\n")
        with open(os.path.join(src_root, "chat", "VERSION"), "w", encoding="utf-8") as fh:
            fh.write("1.0.0\n")
        with open(os.path.join(src_root, "video", "dist", "GPL-2.0.txt"), "w", encoding="utf-8") as fh:
            fh.write("GNU GENERAL PUBLIC LICENSE Version 2\n")
        with open(os.path.join(src_root, "video", "dist", "README-MPlayer.txt"), "w", encoding="utf-8") as fh:
            fh.write("MPlayer notice\n")
        with open(os.path.join(src_root, "video", "Resources", "get-mplayer.sh"), "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\necho OK\n")
        with open(os.path.join(src_root, "chat", "marbles", "blue0.png"), "wb") as fh:
            fh.write(b"\x89PNG\r\n\x1a\n")
        with open(os.path.join(src_root, "Api.m"), "w", encoding="utf-8") as fh:
            fh.write("int api_ok(void) { return 1; }\n")
        for rel_main, exec_name, plist_dir in (
            ("main.c", "G4Music", src_root),
            (os.path.join("video", "main.c"), "G4Video", os.path.join(src_root, "video")),
            (os.path.join("chat", "main.c"), "G4Chat", os.path.join(src_root, "chat")),
        ):
            with open(os.path.join(src_root, rel_main), "w", encoding="utf-8") as fh:
                fh.write("#include <stdio.h>\nint main(void) { puts(\"OK\"); return 0; }\n")
            with open(os.path.join(plist_dir, "Info.plist"), "w", encoding="utf-8") as fh:
                fh.write(
                    '<?xml version="1.0" encoding="UTF-8"?>\n'
                    '<plist version="1.0"><dict>\n'
                    '<key>CFBundleExecutable</key><string>%s</string>\n'
                    '<key>CFBundleShortVersionString</key><string>@VERSION@</string>\n'
                    '</dict></plist>\n' % exec_name
                )

        # Imitation compiler: a Linux CI machine has no Objective-C compiler.
        fake_ok_cc = os.path.join(fake_bin, "fake_ok_cc")
        with open(fake_ok_cc, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "out=a.out\n"
                "while [ $# -gt 0 ]; do\n"
                "  if [ \"$1\" = -o ]; then out=$2; shift; fi\n"
                "  shift\n"
                "done\n"
                "printf '#!/bin/sh\\necho OK\\n' > \"$out\"\n"
                "chmod 755 \"$out\"\n"
            )
        os.chmod(fake_ok_cc, 0o755)

        app_zip = os.path.join(drop_dir, "app.zip")
        _zip_dir(src_root, app_zip)

        env = {
            "PATH": fake_bin + os.pathsep + os.environ.get("PATH", ""),
            "DROP_DIR": drop_dir,
            "APPS_DIR": apps_dir,
            "RELEASE_DIR": rel_dir,
            "CC": fake_ok_cc,
            "CFLAGS": "-O2",
            "FRAMEWORKS": "none",
            "NO_LAUNCH": "0",
        }
        res = self._run_g4build(["release"], extra_env=env)
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("RELEASE OK:", res.stdout)

        # Installed app untouched
        with open(sentinel_file, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "DO_NOT_TOUCH\n")
        self.assertFalse(os.path.exists(os.path.join(apps_dir, "G4 Video.app")))
        self.assertFalse(os.path.exists(os.path.join(apps_dir, "G4 Chat.app")))

        # Check all three DMGs and their contents
        expected_dmgs = [
            ("G4-Music-1.1.1.dmg", "G4 Music.app/Contents/MacOS/G4Music"),
            ("G4-Video-1.1.0.dmg", "G4 Video.app/Contents/MacOS/G4Video"),
            ("G4-Chat-1.0.0.dmg", "G4 Chat.app/Contents/MacOS/G4Chat"),
        ]
        for dmg_name, exe_rel in expected_dmgs:
            dmg_path = os.path.join(rel_dir, dmg_name)
            self.assertTrue(os.path.isfile(dmg_path), "missing " + dmg_name)
            with zipfile.ZipFile(dmg_path, "r") as zf:
                names = set(zf.namelist())
                self.assertIn(exe_rel, names)
                self.assertIn("GPL-2.0.txt", names)
                self.assertIn("Read Me.txt", names)
                self.assertIn("Applications.symlink", names)
                self.assertEqual(zf.read("Applications.symlink").decode("utf-8"), "/Applications")
                readme = zf.read("Read Me.txt").decode("utf-8")
                self.assertIn("v2.0", readme)
                self.assertIn("https://github.com/fhoeg/sunflower", readme)
                for n in names:
                    base = os.path.basename(n).lower()
                    self.assertNotEqual(base, "mplayer")
                if dmg_name.startswith("G4-Video"):
                    self.assertIn("G4 Video.app/Contents/Resources/get-mplayer.sh", names)

        # SHA1SUMS.txt lists all 3 DMGs and app.zip with accurate SHA-1
        sums_path = os.path.join(rel_dir, "SHA1SUMS.txt")
        self.assertTrue(os.path.isfile(sums_path))
        with open(sums_path, "r", encoding="utf-8") as fh:
            lines = [ln.strip() for ln in fh if ln.strip()]
        self.assertEqual(len(lines), 4)
        parsed = dict((ln.split()[1], ln.split()[0]) for ln in lines)
        for dmg_name, _ in expected_dmgs:
            with open(os.path.join(rel_dir, dmg_name), "rb") as fh:
                self.assertEqual(parsed[dmg_name], hashlib.sha1(fh.read()).hexdigest())
        with open(app_zip, "rb") as fh:
            self.assertEqual(parsed["app.zip"], hashlib.sha1(fh.read()).hexdigest())

        # Guard: if a forbidden `mplayer` binary sneaks into Resources, release MUST refuse!
        bad_mp = os.path.join(src_root, "video", "Resources", "mplayer")
        with open(bad_mp, "wb") as fh:
            fh.write(b"FAKE_MPLAYER_BINARY")
        _zip_dir(src_root, app_zip)
        rel_dir2 = os.path.join(self.tmp, "OutRelBad")
        res_bad = self._run_g4build(["release"], extra_env=dict(env, RELEASE_DIR=rel_dir2))
        self.assertNotEqual(res_bad.returncode, 0)
        self.assertIn("REFUSING release image", res_bad.stderr)
        self.assertFalse(os.path.exists(os.path.join(rel_dir2, "G4-Video-1.1.0.dmg")))

    def test_get_mplayer_script_all_scenarios(self):
        """S7: get-mplayer.sh handles success, Pi off, file missing, damaged DMG/bin,
        disk full, and cancel with clean unmount and zero half-finished files."""
        script = os.path.join(ROOT, "app", "video", "Resources", "get-mplayer.sh")
        fake_bin = os.path.join(self.tmp, "FakeMPBin")
        os.makedirs(fake_bin)

        fake_mp_bytes = b"#!/bin/sh\necho FAKE_MPLAYER_OK\n"
        fake_mp_sha1 = hashlib.sha1(fake_mp_bytes).hexdigest()
        fake_dmg_bytes = b"FAKE_DMG_PAYLOAD_12345"
        fake_dmg_sha1 = hashlib.sha1(fake_dmg_bytes).hexdigest()

        src_dmg = os.path.join(self.tmp, "src.dmg")
        with open(src_dmg, "wb") as fh:
            fh.write(fake_dmg_bytes)

        # Fake curl controlled by FAKE_CURL_MODE
        fake_curl = os.path.join(fake_bin, "curl")
        with open(fake_curl, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "out=\"\"\n"
                "while [ $# -gt 0 ]; do\n"
                "  case \"$1\" in\n"
                "    -o) out=$2; shift 2 ;;\n"
                "    -m|-w) shift 2 ;;\n"
                "    *) shift ;;\n"
                "  esac\n"
                "done\n"
                "case \"${FAKE_CURL_MODE:-ok}\" in\n"
                "  ok)\n"
                "    cp \"$FAKE_SRC_DMG\" \"$out\"\n"
                "    printf '200'\n"
                "    exit 0 ;;\n"
                "  404)\n"
                "    printf '404'\n"
                "    exit 0 ;;\n"
                "  unreachable)\n"
                "    printf '000'\n"
                "    exit 7 ;;\n"
                "  bad_dmg)\n"
                "    printf 'CORRUPTED' > \"$out\"\n"
                "    printf '200'\n"
                "    exit 0 ;;\n"
                "  diskfull)\n"
                "    echo 'No space left on device' >&2\n"
                "    exit 23 ;;\n"
                "  slow)\n"
                "    sleep 10 &\n"
                "    wait $!\n"
                "    exit 0 ;;\n"
                "esac\n"
            )
        os.chmod(fake_curl, 0o755)

        # Fake hdiutil that records attach/detach state in a marker file
        mount_log = os.path.join(self.tmp, "hdiutil.log")
        fake_hdiutil = os.path.join(fake_bin, "hdiutil")
        with open(fake_hdiutil, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "sub=$1; shift\n"
                "if [ \"$sub\" = \"attach\" ]; then\n"
                "  mnt=\"\"\n"
                "  while [ $# -gt 0 ]; do\n"
                "    case \"$1\" in\n"
                "      -mountpoint) mnt=$2; shift 2 ;;\n"
                "      *) shift ;;\n"
                "    esac\n"
                "  done\n"
                "  echo \"ATTACH $mnt\" >> \"$FAKE_MNT_LOG\"\n"
                "  mkdir -p \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS\"\n"
                "  if [ \"${FAKE_BIN_MODE:-ok}\" = \"ok\" ]; then\n"
                "    cp \"$FAKE_MP_BIN\" \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS/mplayer\"\n"
                "  else\n"
                "    printf 'TAMPERED' > \"$mnt/MPlayer OSX Extended.app/Contents/Resources/Binaries/mpextended.mpBinaries/Contents/MacOS/mplayer\"\n"
                "  fi\n"
                "  if [ \"${FAKE_ATTACH_SLOW:-0}\" = \"1\" ]; then\n"
                "    sleep 10 &\n"
                "    wait $!\n"
                "  fi\n"
                "  exit 0\n"
                "elif [ \"$sub\" = \"detach\" ]; then\n"
                "  echo \"DETACH $*\" >> \"$FAKE_MNT_LOG\"\n"
                "  exit 0\n"
                "fi\n"
            )
        os.chmod(fake_hdiutil, 0o755)

        fake_mp_file = os.path.join(self.tmp, "fake_mp_src")
        with open(fake_mp_file, "wb") as fh:
            fh.write(fake_mp_bytes)

        fake_df = os.path.join(fake_bin, "df")
        with open(fake_df, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/bin/sh\n"
                "printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n'\n"
                "printf '/dev/disk0 1000000 500000 %s 50%% /\\n' \"${FAKE_FREE_KB:-500000}\"\n"
            )
        os.chmod(fake_df, 0o755)

        def run_gm(dest, extra=None):
            env = dict(os.environ)
            env.update({
                "MPLAYER_DMG_SHA1": fake_dmg_sha1,
                "MPLAYER_BIN_SHA1": fake_mp_sha1,
                "CURL_BIN": fake_curl,
                "HDIUTIL_BIN": fake_hdiutil,
                "DF_BIN": fake_df,
                "FAKE_SRC_DMG": src_dmg,
                "FAKE_MP_BIN": fake_mp_file,
                "FAKE_MNT_LOG": mount_log,
            })
            if extra:
                env.update(extra)
            return subprocess.run(
                ["/bin/sh", script, "http://10.77.0.1:8080", dest],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, env=env, timeout=15,
            )

        # 1. Success
        d_ok = os.path.join(self.tmp, "mp_ok")
        r = run_gm(d_ok)
        self.assertEqual(r.returncode, 0, msg=r.stdout + r.stderr)
        self.assertIn("OK " + os.path.join(d_ok, "mplayer.app/Contents/MacOS/mplayer"), r.stdout)
        inst_bin = os.path.join(d_ok, "mplayer.app", "Contents", "MacOS", "mplayer")
        self.assertTrue(os.access(inst_bin, os.X_OK))
        with open(mount_log, "r", encoding="utf-8") as fh:
            mlog = fh.read()
        self.assertIn("ATTACH ", mlog)
        self.assertIn("DETACH ", mlog)
        # No leftover staging dirs
        self.assertEqual(os.listdir(d_ok), ["mplayer.app"])

        # 2. Pi off / unreachable
        d_off = os.path.join(self.tmp, "mp_off")
        r = run_gm(d_off, {"FAKE_CURL_MODE": "unreachable"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR PI_UNREACHABLE ", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_off, "mplayer.app")))

        # 3. Missing on Pi (404)
        d_404 = os.path.join(self.tmp, "mp_404")
        r = run_gm(d_404, {"FAKE_CURL_MODE": "404"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR MISSING_ON_PI ", r.stdout)
        self.assertIn("./setup.sh update", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_404, "mplayer.app")))

        # 4. Damaged DMG checksum
        d_bad_dmg = os.path.join(self.tmp, "mp_baddmg")
        r = run_gm(d_bad_dmg, {"FAKE_CURL_MODE": "bad_dmg"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR BAD_CHECKSUM ", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_bad_dmg, "mplayer.app")))

        # 5. Damaged binary inside DMG (must detach mount!)
        with open(mount_log, "w", encoding="utf-8") as fh:
            fh.write("")
        d_bad_bin = os.path.join(self.tmp, "mp_badbin")
        r = run_gm(d_bad_bin, {"FAKE_BIN_MODE": "bad"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR BAD_CHECKSUM ", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_bad_bin, "mplayer.app")))
        with open(mount_log, "r", encoding="utf-8") as fh:
            mlog = fh.read()
        self.assertIn("ATTACH ", mlog)
        self.assertIn("DETACH ", mlog)

        # 6. Disk full (pre-check and during curl)
        d_full = os.path.join(self.tmp, "mp_full")
        r = run_gm(d_full, {"FAKE_FREE_KB": "100"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR DISK_FULL ", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_full, "mplayer.app")))

        d_full2 = os.path.join(self.tmp, "mp_full2")
        r = run_gm(d_full2, {"FAKE_CURL_MODE": "diskfull"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ERROR DISK_FULL ", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(d_full2, "mplayer.app")))

        # 7. Cancel mid-download (SIGTERM) -> exits promptly, nothing half-finished
        d_cancel = os.path.join(self.tmp, "mp_cancel")
        env_c = dict(os.environ)
        env_c.update({
            "MPLAYER_DMG_SHA1": fake_dmg_sha1,
            "MPLAYER_BIN_SHA1": fake_mp_sha1,
            "CURL_BIN": fake_curl,
            "HDIUTIL_BIN": fake_hdiutil,
            "DF_BIN": fake_df,
            "FAKE_SRC_DMG": src_dmg,
            "FAKE_MP_BIN": fake_mp_file,
            "FAKE_MNT_LOG": mount_log,
            "FAKE_CURL_MODE": "slow",
        })
        proc = subprocess.Popen(
            ["/bin/sh", script, "http://10.77.0.1:8080", d_cancel],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env_c,
        )
        try:
            time.sleep(0.3)
            proc.terminate()
            proc.wait(timeout=5)
        finally:
            if proc.stdout:
                proc.stdout.close()
            if proc.stderr:
                proc.stderr.close()
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse(os.path.exists(os.path.join(d_cancel, "mplayer.app")))
        if os.path.isdir(d_cancel):
            self.assertEqual(os.listdir(d_cancel), [])


class TestMakeIcns(unittest.TestCase):
    """Tests for tools/make-icns and committed app/G4Music.icns (Tiger classic format)."""

    def test_rle_roundtrip_edge_cases(self):
        cases = [
            b"\x00" * 16,
            b"\xff" * 130,
            b"\xaa" * 260,
            bytes(range(256)),
            b"A" * 2 + b"B" * 3 + b"C" * 1 + b"D" * 130 + b"E" * 131 + b"FG",
            bytes((i * 37) & 0xFF for i in range(128 * 128)),
        ]
        for plane in cases:
            enc_r = make_icns.encode_icns_rle_channel(plane)
            enc_g = make_icns.encode_icns_rle_channel(plane[::-1])
            enc_b = make_icns.encode_icns_rle_channel(bytes((b ^ 0x55) for b in plane))
            payload = b"\x00\x00\x00\x00" + enc_r + enc_g + enc_b
            r, g, b = make_icns.decode_icns_rle_rgb(payload, len(plane), has_leading_zeros=True)
            self.assertEqual(r, plane)
            self.assertEqual(g, plane[::-1])
            self.assertEqual(b, bytes((x ^ 0x55) for x in plane))

    def _assert_valid_tiger_icns(self, icns_path, src_png):
        self.assertTrue(os.path.isfile(icns_path), "missing " + icns_path)
        with open(icns_path, "rb") as fh:
            raw = fh.read()

        decoded, chunk_types = make_icns.decode_icns(raw)
        expected_chunks = {b"is32", b"s8mk", b"il32", b"l8mk", b"ih32", b"h8mk", b"it32", b"t8mk"}
        self.assertEqual(chunk_types, expected_chunks)

        # Verify every size has transparent corners (alpha==0) and opaque center (alpha>200)
        for size in (16, 32, 48, 128):
            w, h, rgba = decoded[size]
            self.assertEqual((w, h), (size, size))
            corner_alpha = rgba[3]
            mid_idx = ((size // 2) * size + (size // 2)) * 4 + 3
            center_alpha = rgba[mid_idx]
            self.assertEqual(corner_alpha, 0, "expected transparent corner at %dx%d (%s)" % (size, size, icns_path))
            self.assertGreater(center_alpha, 200, "expected opaque center at %dx%d (%s)" % (size, size, icns_path))

        # Verify macOS sips and iconutil both accept the classic Tiger .icns
        if shutil.which("sips") is not None:
            r_sips = subprocess.run(
                ["sips", "-g", "format", "-g", "pixelWidth", "-g", "hasAlpha", icns_path],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertEqual(r_sips.returncode, 0, msg=r_sips.stderr)
            self.assertIn("format: icns", r_sips.stdout)
            self.assertIn("hasAlpha: yes", r_sips.stdout)

        if shutil.which("iconutil") is not None:
            tmp = tempfile.mkdtemp(prefix="g4iconutil.")
            try:
                iconset = os.path.join(tmp, "out.iconset")
                r_iu = subprocess.run(
                    ["iconutil", "--convert", "iconset", icns_path, "-o", iconset],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                )
                self.assertEqual(r_iu.returncode, 0, msg=r_iu.stderr)
                for name in ("icon_16x16.png", "icon_32x32.png", "icon_48x48.png", "icon_128x128.png"):
                    self.assertTrue(os.path.isfile(os.path.join(iconset, name)), "missing " + name)
            finally:
                shutil.rmtree(tmp, ignore_errors=True)

        # Verify tools/make-icns reproduces identical output from source PNG
        if os.path.isfile(src_png) and shutil.which("sips") is not None:
            tmp = tempfile.mkdtemp(prefix="g4repro.")
            try:
                regen = os.path.join(tmp, "regen.icns")
                r_mk = subprocess.run(
                    [MAKE_ICNS, src_png, regen],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                )
                self.assertEqual(r_mk.returncode, 0, msg=r_mk.stderr)
                with open(regen, "rb") as fh:
                    self.assertEqual(fh.read(), raw)
            finally:
                shutil.rmtree(tmp, ignore_errors=True)

    def test_committed_icns_is_tiger_classic_and_readable_by_sips_and_iconutil(self):
        self._assert_valid_tiger_icns(
            os.path.join(ROOT, "app", "G4Music.icns"),
            os.path.join(ROOT, "icon", "vinyl-icon-1024.png"),
        )
        self._assert_valid_tiger_icns(
            os.path.join(ROOT, "app", "video", "G4Video.icns"),
            os.path.join(ROOT, "icon", "g4-video-icon-1024.png"),
        )
        self._assert_valid_tiger_icns(
            os.path.join(ROOT, "app", "chat", "G4Chat.icns"),
            os.path.join(ROOT, "icon", "g4-chat-icon-1024.png"),
        )

    def test_tiger_portability_static_checks(self):
        # 1. Valid POSIX /bin/sh syntax for both g4build.sh and get-mplayer.sh
        get_mp = os.path.join(ROOT, "app", "video", "Resources", "get-mplayer.sh")
        for script_path in (G4BUILD, get_mp):
            syn = subprocess.run(
                ["/bin/sh", "-n", script_path],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            self.assertEqual(syn.returncode, 0, msg=syn.stderr)

            with open(script_path, "rb") as fh:
                raw = fh.read()
            # 2. Pure ASCII
            self.assertTrue(all(b < 128 for b in raw), "%s must be ASCII only" % script_path)
            text = raw.decode("ascii")
            # 3. No bash 3+ / OpenSSL 1.0+ / GNUisms that fail on Tiger 10.4
            self.assertNotIn("pipefail", text)
            self.assertNotIn("[[", text)
            self.assertIsNone(re.search(r"openssl\b[^\n]*\s-A\b", text))
            self.assertIsNone(re.search(r"mktemp\s+-d\s*($|[;|&`])", text, re.MULTILINE))


if __name__ == "__main__":
    unittest.main()

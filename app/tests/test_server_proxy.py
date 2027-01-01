#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Test HTTP server wrapping tests/dev_server.py stage 1 for app/tests/run.sh.

Adds instrumentation endpoints under /__test/:
  GET  /__test/stats                      -> XML plist with request log & max concurrent prepare
  POST /__test/reset                      -> clear stats, delays, and override mode
  POST /__test/config?mode=...&delay_prepare=...&delay_playlist=...
                                          -> set fault injection / artificial latency
Modes:
  normal         -> delegate to real stage 1 dev_server G4App
  dead_login     -> dev_server with dead_login=True (HTTP 401 plist)
  http_401_empty -> HTTP 401 with empty body (triggers NSURLConnection -1012)
  plain_503      -> HTTP 503 text/plain (simulates nginx @g4_down)
"""

import base64
import http.server
import os
import plistlib
import shutil
import signal
import sys
import tempfile
import threading
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TESTS_DIR = os.path.join(ROOT, "tests")
sys.path.insert(0, TESTS_DIR)
import dev_server  # noqa: E402


# Real 32x18 16:9 JPEG (dark pillarbars, blue+gold centre square) for cover tests.
_TEST_COVER_JPEG = base64.b64decode(
    "/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAASACADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAA"
    "AAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJx"
    "FDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWm"
    "NkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXG"
    "x8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAA"
    "ECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKR"
    "obHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZm"
    "hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK"
    "0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBQMDAwUGBQUFBQYIBg"
    "YGBgYICggICAgICAoKCgoKCgoKDAwMDAwMDg4ODg4PDw8PDw8PDw8P/9sAQwECAgIEBAQHBAQH"
    "EAsJCxAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ/9"
    "0ABAAC/9oADAMBAAIRAxEAPwD8ivBX/I5aD/1/2v8A6NWv17+Gvwb/AOFh6FPrX9r/ANn+Tctb"
    "+X9n83O1Efdu8xP7+MY7da/ITwV/yOWg/wDX/a/+jVr9svgj8RvBnhDwpd6b4i1D7Jcy3skyp5"
    "UsmUaONQcojDqp4zmvYznOeIsBwpisRwvGbxPtIJclNVJcrvze64z087aHzU8BleJzuhSzhxVH"
    "kl8UuRX6a3j+ZxHxK+Df/CvNCg1r+1/7Q865W38v7P5WNyO+7d5j/wBzGMd+tfkJ41/5HLXv+v"
    "8Auv8A0a1ftl8bviN4M8X+FLTTfDuofa7mK9jmZPKljwixyKTl0UdWHGc1+JvjX/kcte/6/wC6"
    "/wDRrUZNnPEWP4UwuI4ojNYn2k0+emqcuVW5fdUYaedtQhgMrw2d16WTuLo8kfhlzq/XW8vzP/"
    "/Q/IrwV/yOWg/9f9r/AOjVr9Da/PLwV/yOWg/9f9r/AOjVr9Da/oPwa/3av/iX5H414n/x6Po/"
    "zCvzy8a/8jlr3/X/AHX/AKNav0Nr88vGv/I5a9/1/wB1/wCjWo8Zf92of4n+QeGH8et6L8z/2Q=="
)


class InstrumentedServer(object):
    def __init__(self, port=0, fake_delay=0.15):
        self.data_dir = tempfile.mkdtemp(prefix="g4-m1-test-srv-")
        self.app = dev_server.build_stage1_app(
            self.data_dir,
            fake_delay=fake_delay,
            dead_login=False,
            debounce_seconds=0.05,
        )
        self.base_handler = dev_server.load_server_module().make_handler_class(self.app)

        self.lock = threading.Lock()
        self.mode = "normal"
        self.delay_prepare = 0.0
        self.delay_stream = 0.0
        self.delay_playlists = 0.0
        self.delay_playlist = 0.0
        self.delay_playlist_id = ""
        self.delay_search = 0.0
        self.delay_artist = 0.0
        self.delay_channel = 0.0
        self.delay_match = 0.0
        self.fail_match_count = 0
        self.requests = []
        self.in_flight_prepare = 0
        self.max_concurrent_prepare = 0
        self.in_flight_match = 0
        self.max_concurrent_match = 0

        self.httpd = self._make_httpd(port)

    def _make_httpd(self, port):
        inst = self
        base_cls = self.base_handler

        class ProxyHandler(base_cls):
            def _send_plist(self, status, obj):
                body = plistlib.dumps(obj, fmt=plistlib.FMT_XML)
                self.send_response(status)
                self.send_header("Content-Type", "application/xml; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _handle_test_control(self):
                parsed = urllib.parse.urlsplit(self.path)
                qs = urllib.parse.parse_qs(parsed.query)
                if parsed.path == "/__test/stats":
                    with inst.lock:
                        snap = {
                            "ok": True,
                            "max_concurrent_prepare": inst.max_concurrent_prepare,
                            "max_concurrent_match": inst.max_concurrent_match,
                            "requests": list(inst.requests),
                            "created_playlists": list(inst.app.data._write_client.created_calls),
                        }
                    self._send_plist(200, snap)
                    return True
                if parsed.path == "/__test/reset":
                    with inst.lock:
                        inst.mode = "normal"
                        inst.delay_prepare = 0.0
                        inst.delay_stream = 0.0
                        inst.delay_playlists = 0.0
                        inst.delay_playlist = 0.0
                        inst.delay_playlist_id = ""
                        inst.delay_search = 0.0
                        inst.delay_artist = 0.0
                        inst.delay_channel = 0.0
                        inst.delay_match = 0.0
                        inst.fail_match_count = 0
                        inst.requests = []
                        inst.in_flight_prepare = 0
                        inst.max_concurrent_prepare = 0
                        inst.in_flight_match = 0
                        inst.max_concurrent_match = 0
                    inst.app.data.set_dead_login(False)
                    inst.app.data._write_client.created_calls = []
                    inst.app.data._write_client.drop_one_on_readback = False
                    inst.app.data._saved_playlists = {}
                    if inst.app.library_save is not None:
                        inst.app.library_save.enabled = True
                        inst.app.library_save._timestamps = []
                        inst.app.library_save._requests = {}
                    self._send_plist(200, {"ok": True})
                    return True
                if parsed.path == "/__test/config":
                    with inst.lock:
                        if "mode" in qs:
                            inst.mode = qs["mode"][0]
                            inst.app.data.set_dead_login(inst.mode == "dead_login")
                            if inst.app.library_save is not None:
                                inst.app.library_save.enabled = (inst.mode != "save_off")
                            inst.app.data._write_client.drop_one_on_readback = (
                                inst.mode == "save_drop_one"
                            )
                        if "delay_prepare" in qs:
                            inst.delay_prepare = float(qs["delay_prepare"][0])
                        if "delay_stream" in qs:
                            inst.delay_stream = float(qs["delay_stream"][0])
                        if "delay_playlists" in qs:
                            inst.delay_playlists = float(qs["delay_playlists"][0])
                        if "delay_playlist" in qs:
                            inst.delay_playlist = float(qs["delay_playlist"][0])
                        if "delay_playlist_id" in qs:
                            inst.delay_playlist_id = qs["delay_playlist_id"][0]
                        if "delay_search" in qs:
                            inst.delay_search = float(qs["delay_search"][0])
                        if "delay_artist" in qs:
                            inst.delay_artist = float(qs["delay_artist"][0])
                        if "delay_channel" in qs:
                            inst.delay_channel = float(qs["delay_channel"][0])
                        if "delay_match" in qs:
                            inst.delay_match = float(qs["delay_match"][0])
                        if "fail_match_count" in qs:
                            inst.fail_match_count = int(qs["fail_match_count"][0])
                    self._send_plist(200, {"ok": True})
                    return True
                return False

            def do_GET(self):
                if self.path.startswith("/__test/"):
                    if self._handle_test_control():
                        return
                parsed = urllib.parse.urlsplit(self.path)
                qs = urllib.parse.parse_qs(parsed.query)
                with inst.lock:
                    mode = inst.mode
                    d_pls = inst.delay_playlists
                    d_pl = inst.delay_playlist
                    d_pl_id = inst.delay_playlist_id
                    d_srch = inst.delay_search
                    d_art = inst.delay_artist
                    d_chan = inst.delay_channel
                    inst.requests.append({
                        "method": "GET",
                        "path": parsed.path,
                        "query": parsed.query,
                        "body": "",
                    })

                if parsed.path == "/api/playlists" and d_pls > 0.0:
                    time.sleep(d_pls)
                if parsed.path == "/api/playlist" and d_pl > 0.0:
                    pid = qs.get("id", [""])[0]
                    if not d_pl_id or pid == d_pl_id:
                        time.sleep(d_pl)
                if parsed.path == "/api/search" and d_srch > 0.0:
                    time.sleep(d_srch)
                if parsed.path == "/api/artist" and d_art > 0.0:
                    time.sleep(d_art)
                if parsed.path == "/api/channel" and d_chan > 0.0:
                    time.sleep(d_chan)

                if mode == "signed_out" and parsed.path == "/api/playlists":
                    self._send_plist(200, {
                        "ok": True,
                        "playlists": [],
                        "signed_out": True,
                        "message": "Playlists need a login. Use Search to play songs, or run ./setup.sh login on the Pi.",
                    })
                    return

                if mode == "signed_out" and parsed.path == "/api/status":
                    payload = inst.app.status_payload()
                    payload["login"] = "signed_out"
                    payload["can_save_playlists"] = False
                    payload.pop("account_name", None)
                    self._send_plist(200, payload)
                    return

                if mode == "old_server" and parsed.path == "/api/status":
                    payload = inst.app.status_payload()
                    payload.pop("can_save_playlists", None)
                    self._send_plist(200, payload)
                    return

                if mode == "http_401_empty":
                    self.send_response(401)
                    self.send_header("WWW-Authenticate", 'Basic realm="g4music"')
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if mode == "plain_503":
                    msg = b"g4-server is not running. Check sudo systemctl status g4-server on the Pi."
                    self.send_response(503)
                    self.send_header("Content-Type", "text/plain")
                    self.send_header("Content-Length", str(len(msg)))
                    self.end_headers()
                    self.wfile.write(msg)
                    return

                if parsed.path.startswith("/media/") and parsed.path.endswith(".jpg"):
                    self.send_response(200)
                    self.send_header("Content-Type", "image/jpeg")
                    self.send_header("Content-Length", str(len(_TEST_COVER_JPEG)))
                    self.end_headers()
                    self.wfile.write(_TEST_COVER_JPEG)
                    return

                super(ProxyHandler, self).do_GET()

            def do_POST(self):
                if self.path.startswith("/__test/"):
                    # Drain optional body
                    cl = int(self.headers.get("Content-Length", "0") or "0")
                    if cl > 0:
                        self.rfile.read(cl)
                    if self._handle_test_control():
                        return

                parsed = urllib.parse.urlsplit(self.path)
                cl = int(self.headers.get("Content-Length", "0") or "0")
                raw_body = self.rfile.read(cl) if cl > 0 else b""
                body_text = raw_body.decode("utf-8", errors="replace")

                is_prepare = (parsed.path == "/api/prepare")
                is_stream = (parsed.path == "/api/stream")
                is_match = (parsed.path == "/api/match")
                fail_match_now = False
                with inst.lock:
                    mode = inst.mode
                    d_prep = inst.delay_prepare
                    d_stream = inst.delay_stream
                    d_match = inst.delay_match
                    inst.requests.append({
                        "method": "POST",
                        "path": parsed.path,
                        "query": parsed.query,
                        "body": body_text,
                    })
                    if is_prepare:
                        inst.in_flight_prepare += 1
                        if inst.in_flight_prepare > inst.max_concurrent_prepare:
                            inst.max_concurrent_prepare = inst.in_flight_prepare
                    if is_match:
                        inst.in_flight_match += 1
                        if inst.in_flight_match > inst.max_concurrent_match:
                            inst.max_concurrent_match = inst.in_flight_match
                        if inst.fail_match_count > 0:
                            inst.fail_match_count -= 1
                            fail_match_now = True

                try:
                    if is_prepare and d_prep > 0.0:
                        time.sleep(d_prep)
                    if is_stream and d_stream > 0.0:
                        time.sleep(d_stream)
                    if is_match and d_match > 0.0:
                        time.sleep(d_match)
                    if is_match and fail_match_now:
                        self._send_plist(503, {
                            "ok": False,
                            "error": {
                                "code": "offline",
                                "message": "The Pi cannot reach YouTube right now.",
                            },
                        })
                        return

                    if parsed.path == "/api/library/create" and mode == "save_unknown":
                        self._send_plist(502, {
                            "ok": False,
                            "error": {
                                "code": "save_unknown",
                                "message": "YouTube did not confirm. Check your playlists before saving again.",
                            },
                        })
                        return
                    if parsed.path == "/api/library/create" and mode == "save_drop_conn":
                        self.close_connection = True
                        return

                    if mode == "http_401_empty":
                        self.send_response(401)
                        self.send_header("WWW-Authenticate", 'Basic realm="g4music"')
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    if mode == "plain_503":
                        msg = b"g4-server is not running. Check sudo systemctl status g4-server on the Pi."
                        self.send_response(503)
                        self.send_header("Content-Type", "text/plain")
                        self.send_header("Content-Length", str(len(msg)))
                        self.end_headers()
                        self.wfile.write(msg)
                        return

                    # Re-expose raw_body to base_cls.do_POST
                    import io
                    orig_rfile = self.rfile
                    self.rfile = io.BytesIO(raw_body)
                    try:
                        super(ProxyHandler, self).do_POST()
                    finally:
                        self.rfile = orig_rfile
                finally:
                    if is_prepare:
                        with inst.lock:
                            inst.in_flight_prepare -= 1
                    if is_match:
                        with inst.lock:
                            inst.in_flight_match -= 1

            def log_message(self, fmt, *args):
                pass

        return http.server.ThreadingHTTPServer(("127.0.0.1", port), ProxyHandler)

    def serve(self, ready_file=None):
        self.app.queue.start()
        host, port = self.httpd.server_address
        url = "http://%s:%d" % (host, port)
        if ready_file:
            with open(ready_file, "w", encoding="utf-8") as fh:
                fh.write(url + "\n")
        print(url, flush=True)
        try:
            self.httpd.serve_forever(poll_interval=0.2)
        except KeyboardInterrupt:
            pass
        finally:
            self.httpd.server_close()
            self.app.queue.stop()
            if self.app.video_stream is not None:
                self.app.video_stream.stop()
            shutil.rmtree(self.data_dir, ignore_errors=True)


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    ready_file = sys.argv[2] if len(sys.argv) > 2 else None
    srv = InstrumentedServer(port=port, fake_delay=0.12)

    def _stop(_sig, _frame):
        raise KeyboardInterrupt()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    srv.serve(ready_file=ready_file)


if __name__ == "__main__":
    main()

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Offline unit and integration tests for live video streaming and search.

Covers:
- MP4 sidx (v0 and v1) parsing, K/audio segment selection, exact ffmpeg
  pipe-muxing command, zero-loss streaming through pipes.
- Bounded YouTube range requests (256 KB to 2 MB), retries, 403 fallback
  under work/fetch.lock, strict https/*.googlevideo.com host enforcement.
- Single active stream; new POST /api/stream or GET /stream/... ends
  previous preparation and stream; disconnect or stop cleans up process groups.
- Paused reader backpressure prevents unbounded fetching.
- Rate limits (20/h, 100/day) persisted; 5 h jump cache; 429 cross-pause;
  rejection of >3 h, live, missing length, invalid inputs.
- No cookies in yt-dlp commands; no .googlevideo.com URL in answers, logs,
  errors, or ffmpeg argv.
- nginx /stream/ config, setup.sh cleanup of old /var/lib/g4music/video,
  g4-verify check for absent old video cache.
"""

import fcntl
import http.client
import io
import json
import os
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS_DIR)
import common  # noqa: E402
import dev_server  # noqa: E402

import config  # noqa: E402
import fetchcmd  # noqa: E402
import ids  # noqa: E402
import videosearch  # noqa: E402
import videostream  # noqa: E402
import ytdata  # noqa: E402

g4_fetch = common.load_script(
    "g4_fetch_mplayer_test_mod",
    os.path.join(common.ROOT, "pi", "bin", "g4-fetch"),
)
g4_probe = common.load_script(
    "g4_probe_mplayer_test_mod",
    os.path.join(common.ROOT, "pi", "bin", "g4-probe"),
)
g4_verify = common.load_script(
    "g4_verify_mplayer_test_mod",
    os.path.join(common.ROOT, "pi", "bin", "g4-verify"),
)


def _box(tag, payload):
    return struct.pack(">I", 8 + len(payload)) + tag.encode("latin-1") + payload


def make_dash_mp4(seg_payloads, seg_durations, timescale=1000, version=0,
                  earliest_pts=0, pad_before_sidx=0):
    """Build a synthetic DASH fragmented MP4 with ftyp + moov + sidx + segments."""
    ftyp = _box("ftyp", b"dash\x00\x00\x00\x00iso6mp41")
    moov_body = b"M" * max(16, pad_before_sidx)
    moov = _box("moov", moov_body)

    # Build sidx payload
    ref_count = len(seg_payloads)
    if version == 0:
        sidx_hdr = struct.pack(">BBHIIIIHH",
                               0, 0, 0, 1, timescale, earliest_pts, 0,
                               0, ref_count)
    else:
        sidx_hdr = struct.pack(">BBHIIQQHH",
                               1, 0, 0, 1, timescale, earliest_pts, 0,
                               0, ref_count)
    entries = []
    for data, dur in zip(seg_payloads, seg_durations):
        w0 = len(data) & 0x7FFFFFFF
        entries.append(struct.pack(">III", w0, dur, 0x80000000))
    sidx = _box("sidx", sidx_hdr + b"".join(entries))
    media = b"".join(seg_payloads)
    full = ftyp + moov + sidx + media
    init_bytes = ftyp + moov
    return full, init_bytes


class FakeClock(object):
    def __init__(self, start=1000.0):
        self.now = float(start)

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += float(seconds)


class FakeYouTubeBackend(object):
    """In-memory imitation of *.googlevideo.com supporting Range, 403, redirects, drops."""

    def __init__(self, files_by_path):
        self.files = dict(files_by_path)  # path -> bytes
        self.forbidden_paths = set()
        self.forbidden_last_byte_paths = set()
        self.rate_limit_paths = set()
        self.redirects = {}  # path -> Location URL
        self.drop_once_paths = {}  # path -> remaining drops
        self.requests = []
        self.lock = threading.Lock()

    def conn_factory(self, host, port, timeout, ssl_ctx):
        return _FakeHTTPConn(self, host, port)


class _FakeHTTPResp(object):
    def __init__(self, status, headers, body, drop_midway=False):
        self.status = status
        self._headers = {k.lower(): v for k, v in headers.items()}
        self._buf = io.BytesIO(body)
        self._drop_midway = drop_midway

    def getheader(self, name, default=None):
        return self._headers.get(name.lower(), default)

    def read(self, n=-1):
        if self._drop_midway:
            self._drop_midway = False
            raise ConnectionResetError("simulated dropped connection")
        return self._buf.read(n)


class _FakeHTTPConn(object):
    def __init__(self, backend, host, port):
        self.backend = backend
        self.host = host
        self.port = port
        self._resp = None

    def request(self, method, path, headers=None):
        hdrs = headers or {}
        rng = hdrs.get("Range", "")
        with self.backend.lock:
            self.backend.requests.append({
                "method": method,
                "host": self.host,
                "path": path,
                "range": rng,
            })
            if path in self.backend.redirects:
                self._resp = _FakeHTTPResp(
                    302, {"Location": self.backend.redirects[path]}, b"")
                return
            if path in self.backend.rate_limit_paths:
                self._resp = _FakeHTTPResp(429, {}, b"Too Many Requests")
                return
            if path in self.backend.forbidden_paths:
                self._resp = _FakeHTTPResp(403, {}, b"Forbidden")
                return
            drops = self.backend.drop_once_paths.get(path, 0)
            if drops > 0:
                self.backend.drop_once_paths[path] = drops - 1
                self._resp = _FakeHTTPResp(206, {}, b"", drop_midway=True)
                return
            data = self.backend.files.get(path)

        if data is None:
            self._resp = _FakeHTTPResp(404, {}, b"Not Found")
            return

        total = len(data)
        if not rng.startswith("bytes=") or "-" not in rng:
            self._resp = _FakeHTTPResp(400, {}, b"Missing Range")
            return
        start_s, end_s = rng[len("bytes="):].split("-", 1)
        if not start_s or not end_s:
            # Open-ended ranges must never be sent!
            self._resp = _FakeHTTPResp(400, {}, b"Open-ended Range forbidden")
            return
        start = int(start_s)
        end = min(int(end_s), total - 1)
        if path in self.backend.forbidden_last_byte_paths and start == total - 1:
            self._resp = _FakeHTTPResp(403, {}, b"Forbidden last byte")
            return
        if start > end or start >= total:
            self._resp = _FakeHTTPResp(416, {}, b"")
            return
        chunk = data[start:end + 1]
        self._resp = _FakeHTTPResp(
            206,
            {"Content-Range": "bytes %d-%d/%d" % (start, end, total)},
            chunk,
        )

    def getresponse(self):
        return self._resp

    def close(self):
        pass


class _FakeSocket(object):
    def __init__(self, raw_request):
        self._rfile = io.BytesIO(raw_request)
        self._wfile = io.BytesIO()

    def makefile(self, mode, buffering=-1):
        return self._rfile if "r" in mode else self._wfile

    def sendall(self, data):
        self._wfile.write(data)

    def settimeout(self, t):
        pass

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


def _make_fake_ffmpeg(tmp_dir, mode="copy"):
    """Write a Python imitation ffmpeg script that reads pipe:<v> and pipe:<a>."""
    path = os.path.join(tmp_dir, "fake_ffmpeg_%s.py" % mode)
    body = """#!/usr/bin/env python3
import os, struct, sys, threading, time
args = sys.argv[1:]
fds = []
for i, a in enumerate(args):
    if a == "-i" and i + 1 < len(args) and args[i + 1].startswith("pipe:"):
        fds.append(int(args[i + 1].split(":", 1)[1]))

mode = %r
if mode == "hang":
    # Emit header then hang until killed (tests P4 cleanup).
    os.write(1, b"FLV\\x01\\x05\\x00\\x00\\x00\\x09\\x00\\x00\\x00\\x00")
    while True:
        time.sleep(0.5)

# Read both input pipes completely and emit tagged payload on stdout.
def read_all(fd):
    parts = []
    while True:
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        parts.append(chunk)
    return b"".join(parts)

out = {}
def reader(idx, fd):
    out[idx] = read_all(fd)
threads = [threading.Thread(target=reader, args=(i, fd)) for i, fd in enumerate(fds)]
for t in threads: t.start()
for t in threads: t.join()

vdata = out.get(0, b"")
adata = out.get(1, b"")
payload = b"FLV\\x01\\x05\\x00\\x00\\x00\\x09\\x00\\x00\\x00\\x00" + struct.pack(">II", len(vdata), len(adata)) + vdata + adata
view = memoryview(payload)
pos = 0
while pos < len(payload):
    n = os.write(1, view[pos:pos + 65536])
    if n <= 0:
        break
    pos += n
""" % mode
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(body)
    os.chmod(path, 0o755)
    return path


class VideoCommandAndSearchTests(unittest.TestCase):
    """No cookies in video search/streaming; g4-fetch --video removed."""

    def test_video_json_and_search_cmds_never_pass_cookies(self):
        for cmd in (
            fetchcmd.yt_dlp_video_json_cmd("aqz-KE-bpKQ", client="visionos"),
            fetchcmd.yt_dlp_video_json_cmd("aqz-KE-bpKQ", client=None),
            fetchcmd.yt_dlp_video_search_cmd("--exec rm -rf /", limit=20),
        ):
            self.assertNotIn("--cookies", cmd)
            self.assertNotIn("--cookies-from-browser", cmd)
            self.assertFalse(any("cookie" in a.lower() for a in cmd))
            self.assertIn("--ignore-config", cmd)
            self.assertEqual(cmd[-2], "--")

    def test_video_search_omits_cached_and_filters_live_and_urls(self):
        raw = {
            "entries": [
                {
                    "id": "VIDok000001",
                    "title": "  Good <Video> & äöü 🎬  ",
                    "channel": "Demo Channel",
                    "duration": 635.4,
                    "view_count": 42000,
                    "url": "https://rr1.googlevideo.com/videoplayback?sig=SECRET",
                },
                {"id": "VIDlive0001", "title": "Live", "duration": 100, "is_live": True},
                {"id": "VIDupcm0001", "title": "Up", "duration": 100, "live_status": "is_upcoming"},
                {"id": "VIDnodur001", "title": "NoDur", "duration": None},
                {"id": "VIDtoolong1", "title": "Long", "duration": 14400},
            ]
        }
        vids = videosearch.extract_video_search_results(raw)
        self.assertEqual(len(vids), 2)
        v = vids[0]
        self.assertEqual(v["id"], "VIDok000001")
        self.assertEqual(v["duration"], 635)
        self.assertTrue(v["playable"])
        self.assertNotIn("cached", v)
        self.assertNotIn("url", v)
        self.assertEqual(vids[1]["id"], "VIDtoolong1")
        self.assertFalse(vids[1]["playable"])

    def test_g4_fetch_video_flag_is_removed(self):
        with self.assertRaises(g4_fetch.UsageError):
            g4_fetch.parse_options(["--video", "aqz-KE-bpKQ"])


class SidxAndUrlValidationTests(unittest.TestCase):
    """P2 & P3: sidx parsing, segment picking, URL & redirect validation."""

    def test_sidx_v0_and_v1_parsing_and_segment_selection(self):
        segs_data = [b"SEG0" * 100, b"SEG1" * 120, b"SEG2" * 80]
        segs_dur = [5000, 5000, 4000]  # 5s, 5s, 4s at timescale 1000
        for ver in (0, 1):
            mp4, init_bytes = make_dash_mp4(
                segs_data, segs_dur, timescale=1000, version=ver)
            idx = videostream.parse_mp4_sidx(mp4)
            self.assertEqual(idx.init_bytes, init_bytes)
            self.assertEqual(len(idx.segments), 3)
            self.assertAlmostEqual(idx.segments[0].start_time, 0.0)
            self.assertAlmostEqual(idx.segments[1].start_time, 5.0)
            self.assertAlmostEqual(idx.segments[2].start_time, 10.0)
            # Check exact byte offsets match payload
            for seg, expected in zip(idx.segments, segs_data):
                self.assertEqual(mp4[seg.offset:seg.offset + seg.size], expected)

            self.assertEqual(videostream.pick_video_segment(idx.segments, 0.0).index, 0)
            self.assertEqual(videostream.pick_video_segment(idx.segments, 4.9).index, 0)
            self.assertEqual(videostream.pick_video_segment(idx.segments, 5.0).index, 1)
            self.assertEqual(videostream.pick_video_segment(idx.segments, 9.9).index, 1)
            self.assertEqual(videostream.pick_video_segment(idx.segments, 12.0).index, 2)

    def test_sidx_beyond_initial_prefix_raises_incomplete(self):
        mp4, _ = make_dash_mp4([b"A" * 50], [3000], pad_before_sidx=4000)
        with self.assertRaises(videostream.IncompleteIndexError) as ctx:
            videostream.parse_mp4_sidx(mp4[:512])
        self.assertGreater(ctx.exception.needed_end, 512)

    def test_validate_googlevideo_url(self):
        videostream.validate_googlevideo_url(
            "https://rr1---sn-4g5e6nze.googlevideo.com/videoplayback?id=1")
        for bad in (
            "http://rr1.googlevideo.com/videoplayback",
            "https://googlevideo.com/videoplayback",
            "https://evil.example/videoplayback",
            "https://rr1.googlevideo.com.evil.example/videoplayback",
            "https://notgooglevideo.com/videoplayback",
            "https://user:pass@rr1.googlevideo.com/videoplayback",
            "https://rr1.googlevideo.com:8443/videoplayback",
            "file:///etc/passwd",
            "https://rr1.googlevideo.com/x\r\nInject: 1",
        ):
            with self.assertRaises(videostream.StreamUrlError, msg=bad):
                videostream.validate_googlevideo_url(bad)

    def test_redirect_to_foreign_host_or_http_is_refused(self):
        backend = FakeYouTubeBackend({"/ok": b"hello"})
        backend.redirects["/evil_redir"] = "https://evil.example/steal"
        backend.redirects["/http_redir"] = "http://rr2.googlevideo.com/ok"
        backend.redirects["/good_redir"] = "https://rr2.googlevideo.com/ok"

        fetcher = videostream.RangeFetcher(conn_factory=backend.conn_factory)
        with self.assertRaises(videostream.StreamUrlError):
            fetcher.fetch_range("https://rr1.googlevideo.com/evil_redir", 0, 10)
        with self.assertRaises(videostream.StreamUrlError):
            fetcher.fetch_range("https://rr1.googlevideo.com/http_redir", 0, 10)
        # Valid https://*.googlevideo.com redirect succeeds
        data, total = fetcher.fetch_range(
            "https://rr1.googlevideo.com/good_redir", 0, 4)
        self.assertEqual(data, b"hello")
        self.assertEqual(total, 5)

    def test_range_cap_refuses_over_2mb(self):
        fetcher = videostream.RangeFetcher()
        with self.assertRaises(ValueError):
            fetcher.fetch_range(
                "https://rr1.googlevideo.com/v", 0, videostream.MAX_RANGE_BYTES)

    def test_ffmpeg_command_matches_plan_and_contains_no_urls(self):
        cmd = videostream.build_ffmpeg_stream_cmd(5, 7, 123.5)
        self.assertEqual(cmd[0], "ffmpeg")
        self.assertIn("-nostdin", cmd)
        self.assertIn("-copyts", cmd)
        self.assertIn("pipe:5", cmd)
        self.assertIn("pipe:7", cmd)
        self.assertIn("noise=drop=lt(pts*tb\\,123.500000)", cmd)
        self.assertEqual(cmd[cmd.index("-output_ts_offset") + 1], "-123.500000")
        self.assertEqual(cmd[cmd.index("-flvflags") + 1], "no_duration_filesize")
        self.assertEqual(cmd[cmd.index("-flush_packets") + 1], "1")
        self.assertEqual(cmd[-2:], ["flv", "pipe:1"])
        self.assertFalse(any("googlevideo" in a or "http" in a for a in cmd))


class VideoStreamServiceTests(unittest.TestCase):
    """P2-P7: streaming, 403 fallback, lock, caching, limits, cleanup, no URL leaks."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-vstream-")
        # Build multi-MB synthetic 240p/360p video + audio DASH files so chunk
        # doubling (256 KB -> 512 KB -> 1 MB -> 2 MB) is exercised!
        self.v_segs = [
            (b"V0" * (200 * 1024)),  # 400 KB, t=0..5
            (b"V1" * (300 * 1024)),  # 600 KB, t=5..10
            (b"V2" * (400 * 1024)),  # 800 KB, t=10..15
            (b"V3" * (600 * 1024)),  # 1200 KB, t=15..20
        ]
        self.a_segs = [
            (b"A0" * (100 * 1024)),  # 200 KB, t=0..7
            (b"A1" * (120 * 1024)),  # 240 KB, t=7..14
            (b"A2" * (100 * 1024)),  # 200 KB, t=14..20
        ]
        self.v_mp4, self.v_init = make_dash_mp4(self.v_segs, [5000, 5000, 5000, 5000])
        self.a_mp4, self.a_init = make_dash_mp4(self.a_segs, [7000, 7000, 6000])

        self.backend = FakeYouTubeBackend({
            "/v133": self.v_mp4,
            "/v134": self.v_mp4,
            "/a140": self.a_mp4,
            "/v133_fallback": self.v_mp4,
            "/a140_fallback": self.a_mp4,
        })
        self.ffmpeg_copy = _make_fake_ffmpeg(self.dir, mode="copy")
        self.ffmpeg_hang = _make_fake_ffmpeg(self.dir, mode="hang")
        self.logs = []

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def _ytdlp_json(self, vid, v_path="/v133", a_path="/a140",
                    duration=20, extra_fields=None, audio_id="140"):
        payload = {
            "id": vid,
            "title": "Test Video " + vid,
            "duration": duration,
            "is_live": False,
            "live_status": "not_live",
            "formats": [
                {"format_id": "133", "url": "https://rr1.googlevideo.com" + v_path,
                 "width": 426, "height": 240, "filesize": len(self.v_mp4)},
                {"format_id": "134", "url": "https://rr1.googlevideo.com/v134",
                 "width": 640, "height": 360, "filesize": len(self.v_mp4)},
                {"format_id": audio_id, "url": "https://rr1.googlevideo.com" + a_path,
                 "filesize": len(self.a_mp4)},
            ],
        }
        if extra_fields:
            payload.update(extra_fields)
        return json.dumps(payload)

    def _make_service(self, ytdlp_runner, ffmpeg_bin=None, clock=None,
                      wall_clock=None, cfg=None, on_rate_limited=None,
                      state_path=None):
        fetcher = videostream.RangeFetcher(conn_factory=self.backend.conn_factory)
        return videostream.VideoStreamService(
            config=cfg or config.ServerConfig(),
            state_path=state_path or os.path.join(self.dir, "stream-state.json"),
            lock_path=os.path.join(self.dir, "fetch.lock"),
            ffmpeg_bin=ffmpeg_bin or self.ffmpeg_copy,
            fetcher=fetcher,
            ytdlp_runner=ytdlp_runner,
            clock=clock,
            wall_clock=wall_clock,
            on_log=self.logs.append,
            on_rate_limited=on_rate_limited,
        )

    def test_p2_p3_full_stream_jump_chunk_sizes_and_dropped_connection_retry(self):
        cmds = []

        def runner(cmd, timeout, cancel_event):
            cmds.append(list(cmd))
            return 0, self._ytdlp_json("VIDtest0001", audio_id="140-18"), ""

        # Simulate one transient dropped connection on /v133
        self.backend.drop_once_paths["/v133"] = 1
        svc = self._make_service(runner)

        # Default quality is 240 (Section 0): selects 133 + 140-18 (dubbed audio)
        res = svc.prepare_stream("VIDtest0001", start=0)
        self.assertTrue(res["ok"])
        self.assertEqual(res["itag"], "133+140-18")
        self.assertEqual(res["width"], 426)
        self.assertEqual(res["height"], 240)
        self.assertEqual(res["start"], 0.0)
        self.assertEqual(res["duration"], 20)
        self.assertNotIn("googlevideo", json.dumps(res))

        # Stream the whole video and verify ZERO bytes lost!
        token = videostream.parse_stream_token(res["url"])
        stream, stdout = svc.open_stream(token)
        raw_out = stdout.read()
        stdout.close()
        svc.release_stream(stream)

        self.assertTrue(raw_out.startswith(b"FLV"))
        v_len, a_len = struct.unpack(">II", raw_out[13:21])
        v_got = raw_out[21:21 + v_len]
        a_got = raw_out[21 + v_len:21 + v_len + a_len]
        self.assertEqual(v_got, self.v_init + b"".join(self.v_segs))
        self.assertEqual(a_got, self.a_init + b"".join(self.a_segs))

        # Verify P3: every YouTube request had bounded Range <= 2 MB, never open-ended!
        v_range_sizes = []
        for req in self.backend.requests:
            rng = req["range"]
            self.assertTrue(rng.startswith("bytes="), req)
            s_str, e_str = rng[6:].split("-", 1)
            self.assertTrue(s_str.isdigit() and e_str.isdigit(), req)
            size = int(e_str) - int(s_str) + 1
            self.assertGreater(size, 0)
            self.assertLessEqual(size, videostream.MAX_RANGE_BYTES)
            if req["path"] == "/v133" and size > 1:
                v_range_sizes.append(size)
        # Chunks should grow from 256 KB -> 512 KB -> 1 MB -> up to 2 MB!
        self.assertGreaterEqual(len(v_range_sizes), 3)
        self.assertEqual(v_range_sizes[0], 256 * 1024)
        self.assertIn(512 * 1024, v_range_sizes)

        # Jump to t=11.0 -> real start K=10.0 (v_seg 2), audio seg containing 10.0 is a_seg 1 (t=7..14)!
        # Uses 5-hour metadata cache -> NO second yt-dlp invocation!
        self.assertEqual(len(cmds), 1)
        res_jump = svc.prepare_stream("VIDtest0001", start=11.0)
        self.assertEqual(len(cmds), 1)  # cached!
        self.assertEqual(res_jump["start"], 10.0)
        tok2 = videostream.parse_stream_token(res_jump["url"])
        stream2, stdout2 = svc.open_stream(tok2)
        raw_out2 = stdout2.read()
        stdout2.close()
        svc.release_stream(stream2)
        v_len2, a_len2 = struct.unpack(">II", raw_out2[13:21])
        v_got2 = raw_out2[21:21 + v_len2]
        a_got2 = raw_out2[21 + v_len2:21 + v_len2 + a_len2]
        self.assertEqual(v_got2, self.v_init + b"".join(self.v_segs[2:]))
        self.assertEqual(a_got2, self.a_init + b"".join(self.a_segs[1:]))

        # Explicit quality=360 picks 134+140-18
        res360 = svc.prepare_stream("VIDtest0001", start=0, quality="360")
        self.assertEqual(res360["itag"], "134+140-18")
        self.assertEqual(res360["width"], 640)
        self.assertEqual(res360["height"], 360)

        # P7: logs contain NO googlevideo URLs
        self.assertFalse(any("googlevideo" in line for line in self.logs))

    def test_p3_403_switches_to_normal_clients_once_holding_fetch_lock(self):
        clients_seen = []
        lock_held_during_normal = []
        lock_path = os.path.join(self.dir, "fetch.lock")

        # visionos URL returns 403 on the last-byte probe!
        self.backend.forbidden_last_byte_paths.add("/v133")

        def runner(cmd, timeout, cancel_event):
            is_visionos = any("visionos" in a for a in cmd)
            clients_seen.append("visionos" if is_visionos else "normal")
            if not is_visionos:
                # Verify work/fetch.lock is held exclusively right now!
                fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
                try:
                    try:
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        lock_held_during_normal.append(False)
                        fcntl.flock(fd, fcntl.LOCK_UN)
                    except OSError:
                        lock_held_during_normal.append(True)
                finally:
                    os.close(fd)
                return 0, self._ytdlp_json(
                    "VID40300001", v_path="/v133_fallback", a_path="/a140_fallback"), ""
            return 0, self._ytdlp_json("VID40300001", v_path="/v133", a_path="/a140"), ""

        svc = self._make_service(runner)
        res = svc.prepare_stream("VID40300001")
        self.assertTrue(res["ok"])
        self.assertEqual(clients_seen, ["visionos", "normal"])
        self.assertEqual(lock_held_during_normal, [True])

        # If normal clients keep returning 403, it gives up after a fixed number
        self.backend.forbidden_paths.add("/v133_fallback")
        clients_seen.clear()
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.prepare_stream("VID40300002")
        self.assertEqual(ctx.exception.code, "not_available")
        self.assertEqual(
            clients_seen,
            ["visionos"] + ["normal"] * videostream.NORMAL_EXTRACT_ATTEMPTS)

    def test_mid_stream_403_and_fetch_failure_evict_cache_and_log_without_urls(self):
        # 1. Mid-stream 403 evicts cached entry so next prepare gets fresh addresses
        yt_calls = []

        def runner(cmd, timeout, cancel_event):
            yt_calls.append(list(cmd))
            if len(yt_calls) == 1:
                return 0, self._ytdlp_json("VIDmid00001", v_path="/v133", a_path="/a140"), ""
            return 0, self._ytdlp_json(
                "VIDmid00001", v_path="/v133_fallback", a_path="/a140_fallback"), ""

        svc = self._make_service(runner)
        res1 = svc.prepare_stream("VIDmid00001", start=0)
        self.assertEqual(len(yt_calls), 1)
        self.assertIn("VIDmid00001", svc._meta_cache)

        # Now expire /v133 with 403 BEFORE streaming starts (simulates mid-stream 403
        # after the initial 256 KB probe buffer is exhausted).
        self.backend.forbidden_paths.add("/v133")
        self.logs.clear()
        tok1 = videostream.parse_stream_token(res1["url"])
        s1, out1 = svc.open_stream(tok1)
        _ = out1.read()
        out1.close()
        svc.release_stream(s1)

        # Cached video must be evicted and one short log line without URLs recorded!
        self.assertNotIn("VIDmid00001", svc._meta_cache)
        giveup_lines = [l for l in self.logs if "feeder gave up" in l]
        self.assertTrue(any("http_403" in l and "VIDmid00001" in l for l in giveup_lines),
                        msg=self.logs)
        self.assertFalse(any("googlevideo" in l or "https://" in l for l in self.logs))

        # Next prepare_stream must re-run yt-dlp and succeed with fresh addresses!
        res2 = svc.prepare_stream("VIDmid00001", start=5.0)
        self.assertEqual(len(yt_calls), 2)
        self.assertEqual(res2["start"], 5.0)

        # 2. Persistent mid-stream fetch failure (> 3 drops) also evicts cache & logs reason
        self.backend.drop_once_paths["/v133_fallback"] = 10
        self.logs.clear()
        tok2 = videostream.parse_stream_token(res2["url"])
        s2, out2 = svc.open_stream(tok2)
        _ = out2.read()
        out2.close()
        svc.release_stream(s2)

        self.assertNotIn("VIDmid00001", svc._meta_cache)
        giveup_lines2 = [l for l in self.logs if "feeder gave up" in l]
        self.assertTrue(any("VIDmid00001" in l and "network error" in l for l in giveup_lines2),
                        msg=self.logs)
        self.assertFalse(any("googlevideo" in l or "https://" in l for l in self.logs))

    def test_p4_one_stream_at_a_time_and_process_cleanup(self):
        def runner(cmd, timeout, cancel_event):
            return 0, self._ytdlp_json("VIDclean001"), ""

        svc = self._make_service(runner, ffmpeg_bin=self.ffmpeg_hang)
        res1 = svc.prepare_stream("VIDclean001")
        tok1 = videostream.parse_stream_token(res1["url"])
        s1, out1 = svc.open_stream(tok1)
        pid1 = s1._proc.pid
        # Read FLV header so ffmpeg is definitely alive
        self.assertTrue(out1.read(13).startswith(b"FLV"))

        # New POST /api/stream kills old ffmpeg immediately!
        res2 = svc.prepare_stream("VIDclean001", start=5.0)
        self.assertIsNotNone(s1._proc.poll())
        out1.close()
        # Old token is now invalid
        self.assertEqual(svc.open_stream(tok1), (None, None))

        # Open second stream then stop() service -> ffmpeg killed & reaped!
        tok2 = videostream.parse_stream_token(res2["url"])
        s2, out2 = svc.open_stream(tok2)
        pid2 = s2._proc.pid
        self.assertNotEqual(pid1, pid2)
        self.assertTrue(out2.read(13).startswith(b"FLV"))
        svc.stop()
        self.assertIsNotNone(s2._proc.poll())
        out2.close()

    def test_p6_limits_persist_across_restart_and_jumps_dont_count(self):
        clock = FakeClock(10000.0)
        wall = FakeClock(1700000000.0)
        state_path = os.path.join(self.dir, "persist-stream-state.json")
        cfg = config.ServerConfig(
            video_max_prepares_per_hour=2,
            video_max_prepares_per_day=3,
        )
        rate_hits = []

        def runner(cmd, timeout, cancel_event):
            vid = cmd[-1].split("v=")[-1]
            return 0, self._ytdlp_json(vid), ""

        svc = self._make_service(
            runner, clock=clock, wall_clock=wall, cfg=cfg,
            on_rate_limited=lambda: rate_hits.append(1),
            state_path=state_path,
        )
        # 2 new videos succeed; jumping in video 1 does NOT count!
        svc.prepare_stream("VIDlim00001", start=0)
        svc.prepare_stream("VIDlim00001", start=10)
        svc.prepare_stream("VIDlim00001", start=15)
        svc.prepare_stream("VIDlim00002", start=0)

        # Restart service from same state_path: hourly count=2 must persist!
        svc2 = self._make_service(
            runner, clock=clock, wall_clock=wall, cfg=cfg,
            state_path=state_path,
        )
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc2.prepare_stream("VIDlim00003")
        self.assertEqual(ctx.exception.code, "paused")

        # Advance 1 hour + 1 s -> 3rd video today succeeds; 4th hits daily limit (3/day)
        clock.advance(3601.0)
        wall.advance(3601.0)
        svc2.prepare_stream("VIDlim00003")
        clock.advance(3601.0)
        wall.advance(3601.0)
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc2.prepare_stream("VIDlim00004")
        self.assertEqual(ctx2.exception.code, "paused")

        # Bot-check rate limit triggers on_rate_limited callback (pauses music too)
        def bot_runner(cmd, timeout, cancel_event):
            return 1, "", "ERROR: Sign in to confirm you're not a bot"

        svc3 = self._make_service(
            bot_runner, on_rate_limited=lambda: rate_hits.append(1),
            state_path=os.path.join(self.dir, "bot-state.json"),
        )
        with self.assertRaises(ytdata.YtDataError) as ctx3:
            svc3.prepare_stream("VIDbot00001")
        self.assertEqual(ctx3.exception.code, "paused")
        self.assertEqual(len(rate_hits), 1)

    def test_p6_rejects_live_too_long_no_duration_and_bad_params(self):
        cases = [
            ({"is_live": True}, "Live streams"),
            ({"live_status": "is_upcoming"}, "Live streams"),
            ({"duration": 14400}, "3 hours"),
            ({"duration": None}, "no known length"),
        ]
        for extra, expected_phrase in cases:
            def runner(cmd, timeout, cancel_event, ex=extra):
                return 0, self._ytdlp_json("VIDbad00001", extra_fields=ex), ""

            svc = self._make_service(
                runner, state_path=os.path.join(self.dir, "st-%s.json" % expected_phrase[:4]))
            with self.assertRaises(ytdata.YtDataError) as ctx:
                svc.prepare_stream("VIDbad00001")
            self.assertEqual(ctx.exception.code, "not_available")
            self.assertIn(expected_phrase, ctx.exception.message)

        svc_ok = self._make_service(lambda c, t, e: (0, self._ytdlp_json("VIDok000001"), ""))
        for bad_id in ("short", "../etc/passwd", "x; id"):
            with self.assertRaises(ytdata.YtDataError) as ctx:
                svc_ok.prepare_stream(bad_id)
            self.assertEqual(ctx.exception.code, "bad_request")
        for bad_start in ("-1", "abc", "nan", "inf", "999999"):
            with self.assertRaises(ytdata.YtDataError) as ctx:
                svc_ok.prepare_stream("VIDok000001", start=bad_start)
            self.assertEqual(ctx.exception.code, "bad_request")
        for bad_q in ("720", "1080", "evil"):
            with self.assertRaises(ytdata.YtDataError) as ctx:
                svc_ok.prepare_stream("VIDok000001", quality=bad_q)
            self.assertEqual(ctx.exception.code, "bad_request")


class ServerStreamApiAndOpsTests(unittest.TestCase):
    """g4-server /api/stream + /stream/, removed routes, nginx/setup/verify."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-stream-srv-")
        self.server_mod = dev_server.load_server_module()
        self.app = dev_server.build_stage1_app(
            self.dir, fake_delay=0.05, debounce_seconds=0.02)
        self.handler_cls = self.server_mod.make_handler_class(self.app)
        self.app.queue.start()

    def tearDown(self):
        self.app.queue.stop()
        self.app.video_stream.stop()
        shutil.rmtree(self.dir, ignore_errors=True)

    def _req(self, method, path, body=None):
        hdrs = {"Host": "127.0.0.1:8081", "Connection": "close"}
        body_bytes = b""
        if body is not None:
            body_bytes = body.encode("utf-8") if isinstance(body, str) else body
            hdrs["Content-Type"] = "application/x-www-form-urlencoded"
            hdrs["Content-Length"] = str(len(body_bytes))
        head = "%s %s HTTP/1.1\r\n" % (method, path)
        for k, v in hdrs.items():
            head += "%s: %s\r\n" % (k, v)
        head += "\r\n"
        sock = _FakeSocket(head.encode("latin-1") + body_bytes)
        self.handler_cls(sock, ("127.0.0.1", 55555), _FakeServer())
        resp = http.client.HTTPResponse(_RespSock(sock.response_bytes), method=method)
        resp.begin()
        data = resp.read()
        return resp.status, dict(resp.getheaders()), data

    def test_api_stream_and_flv_headers_and_removed_kind_video(self):
        # Search kind=youtube has no cached key and no googlevideo URLs
        st, _, body = self._req("GET", "/api/search?q=Retro&kind=youtube")
        self.assertEqual(st, 200)
        d = plistlib.loads(body)
        self.assertTrue(d["ok"])
        self.assertNotIn("cached", d["videos"][0])
        self.assertNotIn("googlevideo.com", body.decode("utf-8"))

        # /api/status has no obsolete video cache fields
        st, _, body = self._req("GET", "/api/status")
        self.assertEqual(st, 200)
        sd = plistlib.loads(body)
        for obsolete in ("video_cache_bytes", "video_cache_limit_bytes",
                         "cached_videos", "current_video_fetch"):
            self.assertNotIn(obsolete, sd)

        # Removed kind=video in /api/prepare and /api/track refused with 400
        st, _, _ = self._req("POST", "/api/prepare", "id=VIDdemo0001&kind=video")
        self.assertEqual(st, 400)
        st, _, _ = self._req("GET", "/api/track?id=VIDdemo0001&kind=video")
        self.assertEqual(st, 400)
        # /video/ is gone (404)
        st, _, _ = self._req("GET", "/video/VIDdemo0001.mp4")
        self.assertEqual(st, 404)

        # GET /api/stream -> 405
        st, hdrs, _ = self._req("GET", "/api/stream")
        self.assertEqual(st, 405)

        # POST /api/stream succeeds (default 240p)
        st, _, body = self._req("POST", "/api/stream", "id=VIDdemo0001&start=12")
        self.assertEqual(st, 200)
        res = plistlib.loads(body)
        self.assertTrue(res["ok"])
        self.assertEqual(res["itag"], "133+140")
        self.assertEqual(res["width"], 426)
        self.assertEqual(res["height"], 240)
        self.assertEqual(res["start"], 10.0)
        self.assertTrue(res["url"].startswith("/stream/"))
        self.assertTrue(res["url"].endswith(".flv"))

        # GET /stream/<token>.flv has exact required headers (no length, no ranges, no chunked)
        st, hdrs, flv = self._req("GET", res["url"])
        self.assertEqual(st, 200)
        lower_hdrs = {k.lower(): v for k, v in hdrs.items()}
        self.assertEqual(lower_hdrs.get("content-type"), "video/x-flv")
        self.assertEqual(lower_hdrs.get("connection"), "close")
        self.assertNotIn("content-length", lower_hdrs)
        self.assertNotIn("accept-ranges", lower_hdrs)
        self.assertNotIn("transfer-encoding", lower_hdrs)
        self.assertTrue(flv.startswith(b"FLV"))

        # POST and HEAD on /stream/<token>.flv refused with 405
        st, _, _ = self._req("POST", res["url"], "")
        self.assertEqual(st, 405)
        st, _, _ = self._req("HEAD", res["url"])
        self.assertEqual(st, 405)

        # Unknown stream token -> 404
        st, _, _ = self._req("GET", "/stream/" + ("0" * 32) + ".flv")
        self.assertEqual(st, 404)

    def test_p11_nginx_install_and_verify_config(self):
        with open(os.path.join(common.ROOT, "pi", "etc", "nginx", "g4music.conf"),
                  "r", encoding="utf-8") as fh:
            nginx_conf = fh.read()
        self.assertNotIn("location /video/", nginx_conf)
        self.assertIn("location /stream/", nginx_conf)
        self.assertIn("limit_except GET", nginx_conf)
        self.assertIn("proxy_buffering off;", nginx_conf)
        self.assertIn("chunked_transfer_encoding off;", nginx_conf)
        self.assertIn("proxy_read_timeout 20m;", nginx_conf)
        self.assertIn("send_timeout 20m;", nginx_conf)

        with open(os.path.join(common.ROOT, "setup.sh"),
                  "r", encoding="utf-8") as fh:
            setup_sh = fh.read()
        self.assertNotIn("media,video,test", setup_sh)
        self.assertIn('rm -rf "$G4_VAR/video"', setup_sh)

        # g4-verify check_no_video_cache
        old_var = g4_verify.layout.VAR_DIR
        g4_verify.layout.VAR_DIR = self.dir
        try:
            self.assertTrue(g4_verify.check_no_video_cache(True))
            os.makedirs(os.path.join(self.dir, "video"))
            self.assertFalse(g4_verify.check_no_video_cache(True))
        finally:
            g4_verify.layout.VAR_DIR = old_var


class ProbeVideoTests(unittest.TestCase):
    """g4-probe --video still takes fetch.lock, uses cookie copy, prints only counts."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-probe-vid-")
        self.old_cookie = g4_probe.layout.COOKIE_FILE
        self.old_work = g4_probe.layout.WORK_DIR
        g4_probe.layout.COOKIE_FILE = os.path.join(self.dir, "secrets", "cookies.txt")
        g4_probe.layout.WORK_DIR = os.path.join(self.dir, "work")
        os.makedirs(os.path.dirname(g4_probe.layout.COOKIE_FILE))
        os.makedirs(g4_probe.layout.WORK_DIR)
        shutil.copy2(
            os.path.join(TESTS_DIR, "fixtures", "cookies-sample.txt"),
            g4_probe.layout.COOKIE_FILE,
        )

    def tearDown(self):
        g4_probe.layout.COOKIE_FILE = self.old_cookie
        g4_probe.layout.WORK_DIR = self.old_work
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_probe_video_uses_cookie_copy_and_prints_counts_only(self):
        def fake_runner(cmd):
            cookie_arg = cmd[cmd.index("--cookies") + 1]
            self.assertNotEqual(
                os.path.abspath(cookie_arg),
                os.path.abspath(g4_probe.layout.COOKIE_FILE),
            )
            self.assertEqual(stat.S_IMODE(os.stat(cookie_arg).st_mode), 0o600)
            if "list=WL" in cmd[-1]:
                return 0, json.dumps({"entries": [{"id": "aaaaaaaaaaa"}] * 3}), ""
            return 0, json.dumps({"entries": [{"id": "ddddddddddd"}] * 12}), ""

        wl, subs = g4_probe.probe_video_counts(runner=fake_runner, wait_seconds=2.0)
        self.assertEqual((wl, subs), (3, 12))


if __name__ == "__main__":
    unittest.main()


class ScaledStreamTests(unittest.TestCase):
    def test_scaling_reencodes_video_only(self):
        cmd = videostream.build_ffmpeg_stream_cmd(5, 7, 0.0, scale=(426, 240))
        self.assertIn("scale=426:240", cmd)
        self.assertEqual(cmd[cmd.index("-c:a") + 1], "copy")
        self.assertNotIn("libx264", videostream.build_ffmpeg_stream_cmd(5, 7, 0.0))


class _FakeThumbResp(object):
    def __init__(self, status, headers, body):
        self.status = status
        self._headers = {k.lower(): v for k, v in headers.items()}
        self._buf = io.BytesIO(body)

    def getheader(self, name, default=None):
        return self._headers.get(name.lower(), default)

    def read(self, n=-1):
        return self._buf.read(n)


class _FakeThumbBackend(object):
    def __init__(self, responses):
        self.responses = dict(responses)  # (host, path) -> (status, hdrs, body) or Exception
        self.requests = []
        self.lock = threading.Lock()

    def conn_factory(self, host, port, timeout, ssl_ctx):
        backend = self

        class _Conn(object):
            def __init__(self):
                self._resp = None

            def request(self, method, path, headers=None):
                with backend.lock:
                    backend.requests.append((host, port, path, timeout))
                    item = backend.responses.get((host, path))
                if isinstance(item, BaseException):
                    raise item
                if item is None:
                    self._resp = _FakeThumbResp(404, {}, b"not found")
                else:
                    st, hdrs, body = item
                    self._resp = _FakeThumbResp(st, hdrs, body)

            def getresponse(self):
                return self._resp

            def close(self):
                pass

        return _Conn()


class VideoUiM1ServerTests(unittest.TestCase):
    """Video search, channel search, channel videos, and thumbnails."""

    def test_u1_exact_ytdlp_commands_and_input_validation(self):
        # Video search page 2 with hostile query
        vcmd = fetchcmd.yt_dlp_video_search_cmd("--exec x &sp=foo äöü", limit=20, page=2)
        self.assertNotIn("--cookies", vcmd)
        self.assertNotIn("--cookies-from-browser", vcmd)
        self.assertIn("--ignore-config", vcmd)
        self.assertIn("--flat-playlist", vcmd)
        self.assertIn("--dump-single-json", vcmd)
        self.assertEqual(vcmd[vcmd.index("--extractor-args") + 1],
                         "youtubetab:approximate_date")
        self.assertEqual(vcmd[vcmd.index("--playlist-items") + 1], "21:40")
        self.assertEqual(vcmd[-2], "--")
        self.assertEqual(vcmd[-1], "ytsearch40:--exec x &sp=foo äöü")

        # Channel search with hostile query (&sp=, --exec, umlauts) -> URL-encoded!
        ccmd = fetchcmd.yt_dlp_channel_search_cmd("--exec x &sp=bad äöü", limit=20, page=2)
        self.assertNotIn("--cookies", ccmd)
        self.assertNotIn("--cookies-from-browser", ccmd)
        self.assertEqual(ccmd[ccmd.index("--playlist-items") + 1], "21:40")
        self.assertEqual(ccmd[-2], "--")
        url = ccmd[-1]
        self.assertTrue(url.startswith("https://www.youtube.com/results?search_query="))
        self.assertTrue(url.endswith("&sp=EgIQAg%3D%3D"))
        # &sp=bad must be percent-encoded inside search_query, never an extra param
        self.assertEqual(url.count("&sp="), 1)
        self.assertIn("%26sp%3Dbad", url)
        self.assertIn("%C3%A4%C3%B6%C3%BC", url)

        # Channel videos list: server builds URL from validated UC... ID
        valid_cid = "UC9-y-6csu5WGm29I7JiwpnA"
        lcmd = fetchcmd.yt_dlp_channel_videos_cmd(valid_cid, limit=30, page=2)
        self.assertNotIn("--cookies", lcmd)
        self.assertNotIn("--cookies-from-browser", lcmd)
        self.assertEqual(lcmd[lcmd.index("--extractor-args") + 1],
                         "youtubetab:approximate_date")
        self.assertEqual(lcmd[lcmd.index("--playlist-items") + 1], "31:60")
        self.assertEqual(lcmd[-2], "--")
        self.assertEqual(
            lcmd[-1],
            "https://www.youtube.com/channel/UC9-y-6csu5WGm29I7JiwpnA/videos",
        )

        # Invalid channel IDs refused (../, 23 chars, 25 chars, wrong prefix)
        for bad_cid in (
            "",
            "../etc/passwd",
            "UC9-y-6csu5WGm29I7Jiwpn",       # 23 chars
            "UC9-y-6csu5WGm29I7JiwpnAA",     # 25 chars
            "AB9-y-6csu5WGm29I7JiwpnA",      # not UC
            "UC9-y-6csu5WGm29I7Jiw/nA",      # slash
            "UC9-y-6csu5WGm29I7Jiw?a=",      # query
        ):
            self.assertFalse(ids.is_channel_id(bad_cid), bad_cid)
            with self.assertRaises(ids.ChannelIdError, msg=bad_cid):
                fetchcmd.yt_dlp_channel_videos_cmd(bad_cid)

    def test_u2_dedup_more_channel_fill_long_videos_and_limits(self):
        clock = FakeClock(1000.0)
        wall = FakeClock(1700000000.0)
        music_pauses = []
        calls = []

        def runner(cmd, timeout):
            calls.append(list(cmd))
            target = cmd[-1]
            items_arg = cmd[cmd.index("--playlist-items") + 1]
            if target.startswith("ytsearch"):
                if items_arg == "1:20":
                    # 20 raw entries: 2 valid (1 under 3h, 1 over 3h), 18 live -> more=True
                    entries = [
                        {
                            "id": "VIDu2000001",
                            "title": "Two Hour Lecture",
                            "channel": "Museum",
                            "channel_id": "UCmuseum0000000000000001",
                            "duration": 7200,  # 2h <= 3h -> playable=True!
                            "view_count": 5000,
                            "timestamp": int(wall()) - 5 * 86400,
                        },
                        {
                            "id": "VIDu2000002",
                            "title": "Four Hour Marathon",
                            "channel": "Museum",
                            "channel_id": "UCmuseum0000000000000001",
                            "duration": 14400,  # 4h > 3h -> playable=False!
                            "view_count": 900,
                            "timestamp": int(wall()) - 40 * 86400,
                        },
                    ] + [
                        {"id": "VIDlive%04d" % i, "title": "Live", "is_live": True, "duration": None}
                        for i in range(18)
                    ]
                    return 0, json.dumps({"entries": entries}), ""
                if items_arg == "21:40":
                    # Repeats VIDu2000001 + all others live -> 0 new videos, but 20 raw -> more=True!
                    entries = [
                        {"id": "VIDu2000001", "title": "Dup", "duration": 100},
                    ] + [
                        {"id": "VIDlive2%03d" % i, "title": "Live", "is_live": True}
                        for i in range(19)
                    ]
                    return 0, json.dumps({"entries": entries}), ""
                if items_arg == "41:60":
                    # Partial page (5 raw entries) -> more=False
                    entries = [
                        {"id": "VIDp300000%d" % i, "title": "P3 %d" % i, "duration": 60}
                        for i in range(5)
                    ]
                    return 0, json.dumps({"entries": entries}), ""
            if "/channel/UCempty00000000000000001/videos" in target:
                return 1, "", "ERROR: [youtube:tab] UCempty00000000000000001: This channel does not have a videos tab"
            if "/channel/UC9-y-6csu5WGm29I7JiwpnA/videos" in target:
                # Channel entries have channel=None and channel_id=None -> server fills in!
                entries = [
                    {
                        "id": "VIDch000001",
                        "title": "Bank Encryption",
                        "channel": None,
                        "channel_id": None,
                        "duration": 671,
                        "view_count": 1400000,
                        "timestamp": int(wall()) - 5 * 86400,
                    }
                ]
                return 0, json.dumps({
                    "title": "Computerphile - Videos",
                    "channel": "Computerphile",
                    "entries": entries,
                }), ""
            return 0, json.dumps({"entries": []}), ""

        svc = videosearch.VideoSearchService(
            runner=runner,
            clock=clock,
            wall_clock=wall,
            max_requests_per_hour=6,
            on_rate_limited=lambda: music_pauses.append(1),
        )

        # Page 1: 2h video playable, 4h video playable=False, age formatted, more=True
        p1 = svc.search_videos("museum", page=1)
        self.assertTrue(p1["more"])
        self.assertEqual(len(p1["videos"]), 2)
        self.assertTrue(p1["videos"][0]["playable"])
        self.assertEqual(p1["videos"][0]["age"], "5 days ago")
        self.assertEqual(p1["videos"][0]["channel_id"], "UCmuseum0000000000000001")
        self.assertFalse(p1["videos"][1]["playable"])
        self.assertEqual(p1["videos"][1]["age"], "1 month ago")

        # Page 2: duplicate VIDu2000001 dropped, all others filtered -> 0 videos, more=True!
        p2 = svc.search_videos("museum", page=2)
        self.assertEqual(p2["videos"], [])
        self.assertTrue(p2["more"])

        # Page 3: partial raw count -> more=False
        p3 = svc.search_videos("museum", page=3)
        self.assertEqual(len(p3["videos"]), 5)
        self.assertFalse(p3["more"])

        # Page limit (> 5 for search, > 10 for channel) refused with bad_request
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.search_videos("museum", page=6)
        self.assertEqual(ctx.exception.code, "bad_request")
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.get_channel_videos("UC9-y-6csu5WGm29I7JiwpnA", page=11)
        self.assertEqual(ctx.exception.code, "bad_request")

        # Channel videos fill in channel name and channel_id
        ch = svc.get_channel_videos("UC9-y-6csu5WGm29I7JiwpnA", page=1)
        self.assertEqual(ch["title"], "Computerphile")
        self.assertFalse(ch["more"])
        self.assertEqual(ch["videos"][0]["channel"], "Computerphile")
        self.assertEqual(ch["videos"][0]["channel_id"], "UC9-y-6csu5WGm29I7JiwpnA")

        # Channel without videos tab gives friendly message
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.get_channel_videos("UCempty00000000000000001", page=1)
        self.assertEqual(ctx.exception.code, "not_available")
        self.assertEqual(ctx.exception.message, "This channel has no videos.")

        # Hourly cap (we used 5 requests so far; 6th succeeds, 7th hits paused WITHOUT pausing G4 Music!)
        svc.search_videos("another_query", page=1)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.search_videos("seventh_query", page=1)
        self.assertEqual(ctx.exception.code, "paused")
        self.assertEqual(music_pauses, [])  # G4 Music NOT paused!

        # Cached page still succeeds even when hourly quota is full
        self.assertEqual(len(svc.search_videos("museum", page=1)["videos"]), 2)

    def test_u3_thumbs_security_caching_pause_and_plutil(self):
        jpeg1 = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
        jpeg2 = b"\xff\xd8\xff\xdb\x00\x43" + (b"\x01" * 100) + b"\xff\xd9"
        huge = b"\xff\xd8\xff\xe0" + (b"\x00" * (65 * 1024))
        not_jpeg = b"<html>not a jpeg</html>"

        backend = _FakeThumbBackend({
            ("i.ytimg.com", "/vi/VIDgood0001/default.jpg"): (200, {}, jpeg1),
            ("i.ytimg.com", "/vi/VIDredir001/default.jpg"): (
                302, {"Location": "https://i.ytimg.com/vi/VIDgood0001/default.jpg"}, b""),
            ("i.ytimg.com", "/vi/VIDhuge0001/default.jpg"): (200, {}, huge),
            ("i.ytimg.com", "/vi/VIDhtml0001/default.jpg"): (200, {}, not_jpeg),
            ("i.ytimg.com", "/vi/VIDerr00001/default.jpg"): ConnectionResetError("boom"),
            ("yt3.googleusercontent.com", "/ok-avatar"): (200, {}, jpeg2),
            ("evil.example", "/steal"): (200, {}, jpeg1),
        })
        paused_flag = [False]
        svc = videosearch.VideoSearchService(
            thumb_fetcher=videosearch.ThumbFetcher(conn_factory=backend.conn_factory),
            pause_check=lambda: (time.time() + 3600) if paused_flag[0] else None,
        )
        # Remember one allowed channel avatar and try to remember a foreign one (must be ignored)
        svc.remember_avatar_url("UCgoodchan00000000000001", "https://yt3.googleusercontent.com/ok-avatar")
        svc.remember_avatar_url("UCevilchan00000000000001", "https://evil.example/steal")

        # Fetch mix of good + redirect + huge + non-jpeg + error + unremembered + evil channel
        thumbs = svc.fetch_thumbs([
            "VIDgood0001",
            "VIDredir001",
            "VIDhuge0001",
            "VIDhtml0001",
            "VIDerr00001",
            "UCgoodchan00000000000001",
            "UCevilchan00000000000001",
            "UCunseen0000000000000001",
        ])
        self.assertEqual(thumbs, {
            "VIDgood0001": jpeg1,
            "UCgoodchan00000000000001": jpeg2,
        })
        # evil.example must NEVER have been contacted!
        self.assertFalse(any(r[0] == "evil.example" for r in backend.requests))

        # Second fetch of cached IDs hits memory cache (no new network calls)
        req_count = len(backend.requests)
        thumbs2 = svc.fetch_thumbs(["VIDgood0001", "UCgoodchan00000000000001"])
        self.assertEqual(thumbs2, thumbs)
        self.assertEqual(len(backend.requests), req_count)

        # While paused: returns {} and makes 0 network requests
        paused_flag[0] = True
        self.assertEqual(svc.fetch_thumbs(["VIDnew00001", "VIDgood0001"]), {})
        self.assertEqual(len(backend.requests), req_count)

        # 31 IDs refused by parse_thumb_ids
        thirty_one = ",".join("VID00000%03d" % i for i in range(31))
        with self.assertRaises(ids.VideoIdError):
            ids.parse_thumb_ids(thirty_one)

        # Serialize plist (<data>) and JSON (base64), check plutil -lint
        server_mod = dev_server.load_server_module()
        plist_body, ctype = server_mod.serialize_api({"ok": True, "thumbs": thumbs}, fmt="plist")
        self.assertIn("application/xml", ctype)
        decoded = plistlib.loads(plist_body)
        self.assertEqual(decoded["thumbs"]["VIDgood0001"], jpeg1)
        if shutil.which("plutil"):
            proc = subprocess.run(
                ["plutil", "-lint", "-"],
                input=plist_body,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr.decode("utf-8", errors="replace"))

        json_body, jctype = server_mod.serialize_api({"ok": True, "thumbs": thumbs}, fmt="json")
        self.assertIn("application/json", jctype)
        import base64
        jdec = json.loads(json_body.decode("utf-8"))
        self.assertEqual(base64.b64decode(jdec["thumbs"]["VIDgood0001"]), jpeg1)

    def test_u3_u4_server_endpoints_channel_search_and_thumbs(self):
        tmp = tempfile.mkdtemp(prefix="g4-m1-srv-")
        server_mod = dev_server.load_server_module()
        app = dev_server.build_stage1_app(tmp, fake_delay=0.05, debounce_seconds=0.02)
        handler_cls = server_mod.make_handler_class(app)
        app.queue.start()
        try:
            def req(method, path, body=None):
                hdrs = {"Host": "127.0.0.1:8081", "Connection": "close"}
                b = b""
                if body is not None:
                    b = body.encode("utf-8")
                    hdrs["Content-Length"] = str(len(b))
                head = "%s %s HTTP/1.1\r\n" % (method, path)
                for k, v in hdrs.items():
                    head += "%s: %s\r\n" % (k, v)
                head += "\r\n"
                sock = _FakeSocket(head.encode("latin-1") + b)
                handler_cls(sock, ("127.0.0.1", 55555), _FakeServer())
                resp = http.client.HTTPResponse(_RespSock(sock.response_bytes), method=method)
                resp.begin()
                return resp.status, dict(resp.getheaders()), resp.read()

            # Channel search
            st, _, body = req("GET", "/api/search?q=computerphile&kind=channels")
            self.assertEqual(st, 200)
            d = plistlib.loads(body)
            self.assertTrue(d["ok"])
            self.assertEqual(d["kind"], "channels")
            self.assertEqual(d["channels"][0]["id"], "UCdemoComputerphile00001")
            self.assertIn("more", d)

            # Channel videos page 1 & page 2
            st, _, body = req("GET", "/api/channel?id=UCdemoComputerphile00001&page=1")
            self.assertEqual(st, 200)
            d = plistlib.loads(body)
            self.assertTrue(d["ok"])
            self.assertEqual(d["title"], "Computerphile")
            self.assertEqual(len(d["videos"]), 30)
            self.assertTrue(d["more"])
            self.assertEqual(d["videos"][0]["channel"], "Computerphile")
            self.assertFalse(d["videos"][2]["playable"])  # 4h marathon

            st, _, body = req("GET", "/api/channel?id=UCdemoEmptyChan000000001")
            self.assertEqual(st, 404)
            d = plistlib.loads(body)
            self.assertEqual(d["error"]["message"], "This channel has no videos.")

            # Invalid channel ID -> 400
            st, _, _ = req("GET", "/api/channel?id=../bad")
            self.assertEqual(st, 400)

            # Thumbs: valid, missing omitted, 31 refused, POST refused 405
            st, _, body = req("GET", "/api/thumbs?ids=VIDdemo0001,VIDmissing1,UCdemoComputerphile00001")
            self.assertEqual(st, 200)
            d = plistlib.loads(body)
            self.assertIn("VIDdemo0001", d["thumbs"])
            self.assertIn("UCdemoComputerphile00001", d["thumbs"])
            self.assertNotIn("VIDmissing1", d["thumbs"])
            self.assertTrue(d["thumbs"]["VIDdemo0001"].startswith(b"\xff\xd8\xff"))

            thirty_one = ",".join("VID00000%03d" % i for i in range(31))
            st, _, _ = req("GET", "/api/thumbs?ids=" + thirty_one)
            self.assertEqual(st, 400)
            st, _, _ = req("POST", "/api/thumbs", "")
            self.assertEqual(st, 405)
            st, _, _ = req("POST", "/api/channel", "")
            self.assertEqual(st, 405)
        finally:
            app.queue.stop()
            app.video_stream.stop()
            shutil.rmtree(tmp, ignore_errors=True)

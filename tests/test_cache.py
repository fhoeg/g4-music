# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/cache.py and g4-verify cache audit."""

import io
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import cache


def _write_bytes(path, size, mtime=None):
    with open(path, "wb") as f:
        f.write(b"x" * size)
    if mtime is not None:
        os.utime(path, (mtime, mtime))


class CacheTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.media = os.path.join(self.dir, "media")
        os.makedirs(self.media)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def _add_track(self, vid, size=1000, mtime=1000.0, with_json=True):
        m4a = os.path.join(self.media, vid + ".m4a")
        _write_bytes(m4a, size, mtime=mtime)
        m3u = os.path.join(self.media, vid + ".m3u")
        with open(m3u, "w", encoding="utf-8") as f:
            f.write("#EXTM3U\n#EXTINF:200,Title %s\n/media/%s.m4a\n" % (vid, vid))
        if with_json:
            cm = cache.CacheManager(self.media)
            cm.write_meta(vid, {"title": "Title " + vid, "itag": "141", "size": size})
            os.utime(cm.json_path(vid), (mtime, mtime))

    def test_step1_track_without_json_works_and_touch_does_not_modify_m4a(self):
        vid = "STEP1track1"
        self._add_track(vid, size=1234, mtime=500.0, with_json=False)
        cm = cache.CacheManager(self.media)
        self.assertTrue(cm.has_track(vid))
        info = cm.get_track_info(vid)
        self.assertEqual(info["size"], 1234)
        self.assertEqual(info["title"], "Title STEP1track1")
        self.assertEqual(info["duration"], 200)

        m4a_mtime_before = os.path.getmtime(cm.m4a_path(vid))
        cm.touch(vid, now=9000.0)
        # m4a was NOT touched; json was created with the new mtime.
        self.assertEqual(os.path.getmtime(cm.m4a_path(vid)), m4a_mtime_before)
        self.assertTrue(os.path.isfile(cm.json_path(vid)))
        self.assertAlmostEqual(os.path.getmtime(cm.json_path(vid)), 9000.0, places=0)

    def test_evicts_oldest_first_and_never_protected_or_recent(self):
        now = 10000.0
        # 4 tracks of ~1000 bytes each; limit 2200 bytes.
        # OLD1 (mtime 1000) -> oldest, evictable
        # OLD2 (mtime 2000) -> second oldest, evictable
        # PROT (mtime 500)  -> very old, but in protected_ids -> MUST STAY
        # RCNT (mtime 9500) -> within 1 hour of now -> MUST STAY
        self._add_track("OLDtrack001", size=1000, mtime=1000.0)
        self._add_track("OLDtrack002", size=1000, mtime=2000.0)
        self._add_track("PROTtrack01", size=1000, mtime=500.0)
        self._add_track("RCNTtrack01", size=1000, mtime=9500.0)

        cm = cache.CacheManager(
            self.media,
            limit_bytes=2500,
            min_free_bytes=0,
            protect_seconds=3600,
            free_bytes_fn=lambda: 10_000_000,
        )
        deleted = cm.enforce_limits(protected_ids=["PROTtrack01"], now=now)
        self.assertEqual(deleted, ["OLDtrack001", "OLDtrack002"])
        self.assertFalse(cm.has_track("OLDtrack001"))
        self.assertFalse(cm.has_track("OLDtrack002"))
        self.assertTrue(cm.has_track("PROTtrack01"))
        self.assertTrue(cm.has_track("RCNTtrack01"))
        self.assertLessEqual(cm.total_bytes(), 2500)

    def test_evicts_when_free_space_below_floor(self):
        now = 10000.0
        self._add_track("OLDtrack001", size=1000, mtime=1000.0)
        self._add_track("OLDtrack002", size=1000, mtime=2000.0)
        free = [500]  # below min_free_bytes=1200

        cm = cache.CacheManager(
            self.media,
            limit_bytes=100_000,
            min_free_bytes=1200,
            protect_seconds=3600,
            free_bytes_fn=lambda: free[0],
        )
        deleted = cm.enforce_limits(now=now)
        self.assertEqual(deleted, ["OLDtrack001"])

    def test_fetch_cover_checks_jpeg_header(self):
        cm = cache.CacheManager(self.media)

        class FakeResp(object):
            def __init__(self, data, status=200):
                self._buf = io.BytesIO(data)
                self.status = status
            def read(self, n=-1):
                return self._buf.read(n)
            def close(self):
                pass

        # Non-JPEG rejected
        ok = cm.fetch_cover("DEVtrack001", opener=lambda req, timeout: FakeResp(b"not-a-jpeg"))
        self.assertFalse(ok)
        self.assertFalse(cm.has_cover("DEVtrack001"))

        # Valid JPEG accepted (tries maxresdefault.jpg first)
        seen_urls = []
        jpeg = b"\xff\xd8\xff\xe0" + b"\x00" * 32 + b"\xff\xd9"

        def opener_maxres(req, timeout):
            seen_urls.append(req.full_url)
            return FakeResp(jpeg)

        ok = cm.fetch_cover("DEVtrack001", opener=opener_maxres)
        self.assertTrue(ok)
        self.assertTrue(cm.has_cover("DEVtrack001"))
        self.assertEqual(
            seen_urls,
            ["https://i.ytimg.com/vi/DEVtrack001/maxresdefault.jpg"],
        )
        self.assertEqual(os.stat(cm.jpg_path("DEVtrack001")).st_mode & 0o777, 0o644)

        # Fallback to mqdefault.jpg when maxresdefault.jpg returns 404 or raises
        fallback_urls = []
        mq_jpeg = b"\xff\xd8\xff\xe0" + b"\x01" * 24 + b"\xff\xd9"

        def opener_fallback(req, timeout):
            fallback_urls.append(req.full_url)
            if req.full_url.endswith("/maxresdefault.jpg"):
                return FakeResp(b"not found", status=404)
            return FakeResp(mq_jpeg, status=200)

        ok = cm.fetch_cover("DEVtrack002", opener=opener_fallback)
        self.assertTrue(ok)
        self.assertEqual(
            fallback_urls,
            [
                "https://i.ytimg.com/vi/DEVtrack002/maxresdefault.jpg",
                "https://i.ytimg.com/vi/DEVtrack002/mqdefault.jpg",
            ],
        )
        with open(cm.jpg_path("DEVtrack002"), "rb") as fh:
            self.assertEqual(fh.read(), mq_jpeg)

        # Oversized JPEG (> _COVER_MAX_BYTES) rejected on maxres, falls back to mqdefault
        oversized = b"\xff\xd8\xff\xe0" + b"\x00" * (cache._COVER_MAX_BYTES + 10)
        ok = cm.fetch_cover(
            "DEVtrack003",
            opener=lambda req, timeout: FakeResp(
                oversized if req.full_url.endswith("/maxresdefault.jpg") else mq_jpeg
            ),
        )
        self.assertTrue(ok)
        with open(cm.jpg_path("DEVtrack003"), "rb") as fh:
            self.assertEqual(fh.read(), mq_jpeg)

        # Oversized on both variants fails cleanly
        ok = cm.fetch_cover(
            "DEVtrack004",
            opener=lambda req, timeout: FakeResp(oversized),
        )
        self.assertFalse(ok)
        self.assertFalse(cm.has_cover("DEVtrack004"))

    def test_audit_media_dir(self):
        self._add_track("DEVtrack001", size=1000, mtime=1000.0)
        ok, problems, _ = cache.audit_media_dir(self.media, limit_mb=1)
        self.assertTrue(ok, problems)

        # Stray file triggers failure
        stray = os.path.join(self.media, "stray.txt")
        open(stray, "w").close()
        ok, problems, _ = cache.audit_media_dir(self.media, limit_mb=1)
        self.assertFalse(ok)
        self.assertTrue(any("unexpected file" in p for p in problems))
        os.remove(stray)

        # Symlink triggers failure
        link = os.path.join(self.media, "DEVtrack002.m4a")
        os.symlink("/etc/passwd", link)
        ok, problems, _ = cache.audit_media_dir(self.media, limit_mb=1)
        self.assertFalse(ok)
        self.assertTrue(any("symlink" in p for p in problems))


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for playlist output."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import playlists

URL = "http://10.77.0.1:8080/media/aqz-KE-bpKQ.m4a"
TITLE = "Big Buck Bunny"
DURATION = 317


class RenderTests(unittest.TestCase):
    def test_m3u_shape(self):
        text = playlists.render_m3u([(URL, TITLE, DURATION)])
        lines = text.splitlines()
        self.assertEqual(lines[0], "#EXTM3U")
        self.assertEqual(lines[1], "#EXTINF:317,Big Buck Bunny")
        self.assertEqual(lines[2], URL)
        self.assertTrue(text.endswith("\n"))

    def test_m3u_fractional_duration_is_truncated(self):
        text = playlists.render_m3u([(URL, TITLE, 317.9)])
        self.assertIn("#EXTINF:317,", text)

    def test_pls_shape(self):
        text = playlists.render_pls([(URL, TITLE, DURATION)])
        lines = text.splitlines()
        self.assertEqual(lines[0], "[playlist]")
        self.assertIn("File1=%s" % URL, lines)
        self.assertIn("Title1=Big Buck Bunny", lines)
        self.assertIn("Length1=317", lines)
        self.assertIn("NumberOfEntries=1", lines)
        self.assertIn("Version=2", lines)

    def test_multiple_entries_are_numbered(self):
        entries = [(URL, "one", 10), ("http://10.77.0.1:8080/media/b.mp3",
                                      "two", 20)]
        text = playlists.render_pls(entries)
        self.assertIn("File2=http://10.77.0.1:8080/media/b.mp3", text)
        self.assertIn("NumberOfEntries=2", text)
        m3u = playlists.render_m3u(entries)
        self.assertEqual(m3u.count("#EXTINF:"), 2)


class WriteTests(unittest.TestCase):
    def test_write_pair_creates_both_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            paths = playlists.write_pair(tmp, "abc123", URL, TITLE, DURATION)
            self.assertEqual(sorted(os.path.basename(p) for p in paths),
                             ["abc123.m3u", "abc123.pls"])
            for path in paths:
                self.assertEqual(oct(os.stat(path).st_mode & 0o777),
                                 oct(0o644))
            with open(os.path.join(tmp, "abc123.m3u")) as f:
                self.assertIn(URL, f.read())
            with open(os.path.join(tmp, "abc123.pls")) as f:
                self.assertIn("File1=%s" % URL, f.read())

    def test_no_part_files_are_left_behind(self):
        with tempfile.TemporaryDirectory() as tmp:
            playlists.write_pair(tmp, "abc123", URL, TITLE, DURATION)
            self.assertEqual(sorted(os.listdir(tmp)),
                             ["abc123.m3u", "abc123.pls"])

    def test_rewrite_replaces_the_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            playlists.write_pair(tmp, "abc123", URL, TITLE, DURATION)
            playlists.write_pair(tmp, "abc123", URL + "2", "Other", 5)
            with open(os.path.join(tmp, "abc123.m3u")) as f:
                self.assertIn(URL + "2", f.read())


if __name__ == "__main__":
    unittest.main()

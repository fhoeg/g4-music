# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for ID and URL parsing."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import ids


class ParseVideoIdTests(unittest.TestCase):
    def test_bare_id_is_accepted(self):
        self.assertEqual(ids.parse_video_id("aqz-KE-bpKQ"), "aqz-KE-bpKQ")

    def test_id_with_leading_dash_and_underscores(self):
        self.assertEqual(ids.parse_video_id("-abc_def123"), "-abc_def123")

    def test_music_url(self):
        url = "https://music.youtube.com/watch?v=aqz-KE-bpKQ"
        self.assertEqual(ids.parse_video_id(url), "aqz-KE-bpKQ")

    def test_www_url_with_extra_parameters(self):
        url = ("https://www.youtube.com/watch?app=desktop&v=aqz-KE-bpKQ"
               "&pp=ygUIaWNlb2xhdGU%3D")
        self.assertEqual(ids.parse_video_id(url), "aqz-KE-bpKQ")

    def test_http_scheme_accepted(self):
        url = "http://youtube.com/watch?v=aqz-KE-bpKQ"
        self.assertEqual(ids.parse_video_id(url), "aqz-KE-bpKQ")

    def test_surrounding_whitespace_is_tolerated(self):
        self.assertEqual(ids.parse_video_id("  aqz-KE-bpKQ \n"),
                         "aqz-KE-bpKQ")

    # --- refusals ---------------------------------------------------------

    def test_other_website_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://evil.example/watch?v=aqz-KE-bpKQ")

    def test_youtube_subdomain_other_than_watch_hosts_refused(self):
        # m.youtube.com is not on the plan's allow list.
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://m.youtube.com/watch?v=aqz-KE-bpKQ")

    def test_shortlink_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://youtu.be/aqz-KE-bpKQ")

    def test_javascript_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("javascript:alert(1)")

    def test_shell_injection_text_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("'x; id'")
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("x; id")

    def test_wrong_length_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("dQw4w9WgXc")       # 10
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("aqz-KE-bpKQz")     # 12

    def test_invalid_characters_are_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("dQw4w9WgXc!")

    def test_watch_path_without_v_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://music.youtube.com/watch")

    def test_url_with_userinfo_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://user@music.youtube.com/watch?v=aqz-KE-bpKQ")

    def test_url_with_port_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://music.youtube.com:8443/watch?v=aqz-KE-bpKQ")

    def test_malformed_bracket_url_is_refused_without_traceback(self):
        # urlsplit('http://[') raises ValueError (Python 3.13); it must
        # become a VideoIdError, not crash (second verifier round, Low).
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("http://[")

    def test_non_numeric_port_is_refused_without_traceback(self):
        # .port raises ValueError lazily on access.
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id(
                "http://music.youtube.com:notaport/watch?v=aqz-KE-bpKQ")

    def test_empty_is_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("")
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id(None)

    def test_non_watch_paths_are_refused(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://music.youtube.com/playlist?list=xyz")
        with self.assertRaises(ids.VideoIdError):
            ids.parse_video_id("https://www.youtube.com/channel/abc")


class WatchUrlTests(unittest.TestCase):
    def test_watch_url_uses_music_host(self):
        self.assertEqual(ids.watch_url("aqz-KE-bpKQ"),
                         "https://music.youtube.com/watch?v=aqz-KE-bpKQ")

    def test_watch_url_rejects_bad_ids(self):
        with self.assertRaises(ids.VideoIdError):
            ids.watch_url("not-an-id")

    def test_roundtrip(self):
        url = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
        vid = ids.parse_video_id(url)
        # The canonical URL must parse back to the same ID.
        self.assertEqual(ids.parse_video_id(ids.watch_url(vid)), vid)


if __name__ == "__main__":
    unittest.main()

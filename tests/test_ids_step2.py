# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for step 2 additions to pi/lib/ids.py."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import ids


class PlaylistIdTests(unittest.TestCase):
    def test_valid_playlist_ids(self):
        for pid in ("LM", "PL1234567890abcdef", "OLAK5uy_abc-123_XYZ"):
            self.assertTrue(ids.is_playlist_id(pid))
            self.assertEqual(ids.parse_playlist_id(pid), pid)

    def test_invalid_playlist_ids_rejected(self):
        for bad in ("", "A", "x" * 65, "../etc", "a/b", "'x; id'",
                    "https://music.youtube.com/playlist?list=LM", "PL 123"):
            self.assertFalse(ids.is_playlist_id(bad), bad)
            with self.assertRaises(ids.PlaylistIdError):
                ids.parse_playlist_id(bad)


class SearchQueryTests(unittest.TestCase):
    def test_valid_queries(self):
        self.assertEqual(ids.validate_search_query("  Big Buck Bunny  "),
                         "Big Buck Bunny")
        self.assertEqual(ids.validate_search_query("äöüß 🎵"), "äöüß 🎵")
        self.assertEqual(len(ids.validate_search_query("a" * 200)), 200)

    def test_over_200_chars_rejected(self):
        with self.assertRaises(ids.SearchQueryError):
            ids.validate_search_query("a" * 201)

    def test_control_chars_and_empty_rejected(self):
        for bad in ("", "   ", "abc\x00def", "line1\nline2", "tab\there",
                    "esc\x1b[31m", "del\x7f", "surr\ud800"):
            with self.assertRaises(ids.SearchQueryError, msg=repr(bad)):
                ids.validate_search_query(bad)


class NextIdsTests(unittest.TestCase):
    def test_valid_next_list(self):
        self.assertEqual(ids.parse_next_ids(""), [])
        self.assertEqual(ids.parse_next_ids(None), [])
        ten = ["VID000000%02d" % i for i in range(10)]
        self.assertEqual(ids.parse_next_ids(",".join(ten)), ten)

    def test_more_than_10_rejected(self):
        eleven = ["VID000000%02d" % i for i in range(11)]
        with self.assertRaises(ids.VideoIdError):
            ids.parse_next_ids(",".join(eleven))

    def test_invalid_entry_rejected(self):
        with self.assertRaises(ids.VideoIdError):
            ids.parse_next_ids("aqz-KE-bpKQ,../bad")


class CleanAndRedactTests(unittest.TestCase):
    def test_clean_text_strips_controls_and_surrogates(self):
        raw = "Hello\x00\x07\x1f\tWorld\n\ud800\ufffe äöü 🎵"
        cleaned = ids.clean_text(raw)
        self.assertEqual(cleaned, "Hello World  äöü 🎵")

    def test_clean_plist_value_drops_none_and_cleans_strings(self):
        data = {
            "ok": True,
            "none_key": None,
            "title": "A\x00B & <C>",
            "items": ["x\x07y", None, {"k": None, "v": "ok\ud800"}],
        }
        cleaned = ids.clean_plist_value(data)
        self.assertNotIn("none_key", cleaned)
        self.assertEqual(cleaned["title"], "AB & <C>")
        self.assertEqual(cleaned["items"], ["xy", {"v": "ok"}])

    def test_redact_urls(self):
        text = "failed fetching https://rr1.googlevideo.com/videoplayback?sig=secret now"
        redacted = ids.redact_urls(text)
        self.assertNotIn("googlevideo.com", redacted)
        self.assertIn("[url]", redacted)


if __name__ == "__main__":
    unittest.main()

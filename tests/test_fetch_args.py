# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for g4-fetch's option parsing (second verifier round, Low).

Covers "--" end-of-options, unknown options and client validation.  The
parser is imported from the hyphen-named script with an explicit loader.
"""

import os
import sys
import unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS)
import common  # noqa: E402

_SCRIPT = os.path.join(os.path.dirname(TESTS), "pi", "bin", "g4-fetch")
mod = common.load_script("g4_fetch_mod", _SCRIPT)


class ParseArgsTests(unittest.TestCase):
    def test_plain_id(self):
        result = mod.parse_args(["aqz-KE-bpKQ"])
        self.assertEqual(result[-1], ["aqz-KE-bpKQ"])
        self.assertEqual(result[:4], (False, False, None, False))

    def test_all_flags(self):
        make_mp3, diagnose, client, premium, rest = mod.parse_args(
            ["--mp3", "--premium-only", "--diagnose", "--client",
             "web_music", "aqz-KE-bpKQ"])
        self.assertEqual((make_mp3, diagnose, premium),
                         (True, True, True))
        self.assertEqual(client, "web_music")
        self.assertEqual(rest, ["aqz-KE-bpKQ"])

    def test_double_dash_ends_options(self):
        # A video ID may start with "--"; give it after "--".
        _, _, _, _, rest = mod.parse_args(["--", "--abc_def123"])
        self.assertEqual(rest, ["--abc_def123"])

    def test_unknown_option_is_a_usage_error(self):
        with self.assertRaises(mod.UsageError):
            mod.parse_args(["--nope", "aqz-KE-bpKQ"])

    def test_client_without_value_is_a_usage_error(self):
        with self.assertRaises(mod.UsageError) as ctx:
            mod.parse_args(["--client"])
        self.assertIn("needs a value", str(ctx.exception))

    def test_bad_client_is_a_usage_error(self):
        with self.assertRaises(mod.UsageError) as ctx:
            mod.parse_args(["--client", "web_music;rm", "aqz-KE-bpKQ"])
        self.assertIn("unknown player client", str(ctx.exception))

    def test_missing_argument_prints_usage(self):
        with self.assertRaises(mod.UsageError) as ctx:
            mod.parse_args([])
        self.assertEqual(str(ctx.exception), "")  # empty -> usage only

    def test_too_many_arguments(self):
        with self.assertRaises(mod.UsageError):
            mod.parse_args(["a", "b"])


class CleanupTests(unittest.TestCase):
    """cleanup() must not destroy a previously published copy."""

    def setUp(self):
        import tempfile
        self.dir = tempfile.mkdtemp()
        self.old_media = mod.layout.MEDIA_DIR
        self.old_work = mod.layout.WORK_DIR
        mod.layout.MEDIA_DIR = os.path.join(self.dir, "media")
        mod.layout.WORK_DIR = os.path.join(self.dir, "work")
        os.makedirs(mod.layout.MEDIA_DIR)
        os.makedirs(mod.layout.WORK_DIR)

    def tearDown(self):
        mod.layout.MEDIA_DIR = self.old_media
        mod.layout.WORK_DIR = self.old_work
        import shutil
        shutil.rmtree(self.dir, ignore_errors=True)

    def _touch(self, rel):
        path = os.path.join(self.dir, rel)
        open(path, "w").close()
        return path

    def test_removes_new_media_files(self):
        m4a = self._touch("media/abc123.m4a")
        self._touch("work/abc123.m4a")
        mod.cleanup("abc123")
        self.assertFalse(os.path.exists(m4a))
        self.assertEqual(os.listdir(mod.layout.WORK_DIR), [])

    def test_keeps_preexisting_published_files(self):
        old = self._touch("media/abc123.m4a")
        self._touch("work/abc123.m4a")
        mod.cleanup("abc123", keep=[old])
        self.assertTrue(os.path.exists(old))
        self.assertEqual(os.listdir(mod.layout.WORK_DIR), [])

    def test_removes_playlists_and_mp3(self):
        for name in ("abc123.m3u", "abc123.pls", "abc123-mp3.m3u",
                     "abc123.mp3"):
            self._touch("media/" + name)
        mod.cleanup("abc123")
        self.assertEqual(os.listdir(mod.layout.MEDIA_DIR), [])


if __name__ == "__main__":
    unittest.main()

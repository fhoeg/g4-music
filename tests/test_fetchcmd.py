# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for the command-line builders used by g4-fetch.

The commands must always be argument *lists* (never a shell string) and
must always carry the required security flags: --ignore-config, --no-playlist,
the cookie file, the cache directory, --fixup never, and the 141/140 format order.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import fetchcmd
import ids


class YtDlpCommandTests(unittest.TestCase):
    def test_is_a_list_of_strings(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        self.assertIsInstance(cmd, list)
        self.assertTrue(all(isinstance(a, str) for a in cmd))

    def test_required_flags_are_present(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        self.assertIn("--ignore-config", cmd)
        self.assertIn("--no-playlist", cmd)
        self.assertIn("--fixup", cmd)
        self.assertEqual(cmd[cmd.index("--fixup") + 1], "never")
        self.assertIn("-f", cmd)
        self.assertEqual(cmd[cmd.index("-f") + 1], "141/140")

    def test_cookie_file_is_passed(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        index = cmd.index("--cookies")
        self.assertTrue(cmd[index + 1].endswith("/secrets/cookies.txt"))

    def test_url_is_canonical_music_url(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        self.assertIn("https://music.youtube.com/watch?v=aqz-KE-bpKQ", cmd)

    def test_output_goes_into_the_work_directory(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        index = cmd.index("-o")
        self.assertEqual(cmd[index + 1],
                         os.path.join("/tmp/work", "aqz-KE-bpKQ.%(ext)s"))

    def test_bad_id_is_refused_before_any_command_is_built(self):
        with self.assertRaises(ids.VideoIdError):
            fetchcmd.yt_dlp_cmd("'x; id'", "/tmp/work")

    def test_pre_process_timestamp_is_requested(self):
        # Lets g4-fetch report extraction and download separately without
        # a second YouTube request (verifier Low: the plan asks for both).
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        i = cmd.index("--print")
        self.assertEqual(cmd[i + 1], "pre_process:EXTRACT_AT=%(epoch)s")

    # --- --client support (verifier finding 7, phase D) -------------------

    def test_client_adds_extractor_args(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work", "web_music")
        i = cmd.index("--extractor-args")
        self.assertEqual(cmd[i + 1], "youtube:player_client=web_music")

    def test_no_client_adds_nothing(self):
        cmd = fetchcmd.yt_dlp_cmd("aqz-KE-bpKQ", "/tmp/work")
        self.assertNotIn("--extractor-args", cmd)

    def test_client_reaches_the_diagnose_commands(self):
        for builder in (fetchcmd.yt_dlp_json_cmd, fetchcmd.yt_dlp_verbose_cmd):
            cmd = builder("aqz-KE-bpKQ", "tv_downgraded")
            i = cmd.index("--extractor-args")
            self.assertEqual(cmd[i + 1],
                             "youtube:player_client=tv_downgraded")

    def test_unknown_client_is_refused(self):
        with self.assertRaises(ValueError):
            fetchcmd.validate_client("web_something_evil")
        with self.assertRaises(ValueError):
            fetchcmd.validate_client("web_music;rm")
        self.assertIsNone(fetchcmd.validate_client(None))

    def test_allowed_clients_include_expected_names(self):
        self.assertIn("web_music", fetchcmd.ALLOWED_CLIENTS)
        self.assertIn("tv_downgraded", fetchcmd.ALLOWED_CLIENTS)

    # --- --diagnose line filter -------------------------------------------

    def test_diagnose_filter_catches_real_client_wording(self):
        text = (
            "[youtube] aqz-KE-bpKQ: Downloading web music player API JSON\n"
            "[youtube] aqz-KE-bpKQ: Downloading tv samsung client config\n"
            "[youtube] aqz-KE-bpKQ: Downloading ios music API JSON\n"
            "[youtube] aqz-KE-bpKQ: Detected YouTube Premium subscription\n"
            "[download] Downloading 100.0% of 5.09MiB\n"
            "[debug] Some verbose detail that must not be printed\n"
        )
        lines = list(fetchcmd.diagnose_lines(text))
        self.assertTrue(any("player API JSON" in l for l in lines))
        self.assertTrue(any("tv samsung client config" in l for l in lines))
        self.assertTrue(any("ios music API JSON" in l for l in lines))
        self.assertTrue(any("Premium subscription" in l for l in lines))
        self.assertFalse(any(l.startswith("[download]") for l in lines))
        self.assertFalse(any("[debug]" in l for l in lines))

    def test_diagnose_filter_on_empty_input(self):
        self.assertEqual(list(fetchcmd.diagnose_lines("")), [])
        self.assertEqual(list(fetchcmd.diagnose_lines(None)), [])


class FfmpegCommandTests(unittest.TestCase):
    def test_repack_uses_stream_copy_and_faststart(self):
        cmd = fetchcmd.ffmpeg_repack_cmd("in.m4a", "out.m4a", "Title", "Artist")
        self.assertIsInstance(cmd, list)
        self.assertIn("-c:a", cmd)
        self.assertEqual(cmd[cmd.index("-c:a") + 1], "copy")
        self.assertIn("-movflags", cmd)
        self.assertEqual(cmd[cmd.index("-movflags") + 1], "+faststart")
        self.assertIn("-f", cmd)
        self.assertEqual(cmd[cmd.index("-f") + 1], "ipod")
        self.assertEqual(cmd[-1], "out.m4a")

    def test_repack_carries_title_and_artist(self):
        cmd = fetchcmd.ffmpeg_repack_cmd("in", "out", "Big Buck Bunny", "Blender")
        self.assertIn("title=Big Buck Bunny", cmd)
        self.assertIn("artist=Blender", cmd)

    def test_repack_uses_metadata_not_shell_assignment(self):
        # The old, dangerous pattern would be -metadata="title=..."; the
        # flag and the value must be separate list items.
        self.assertNotIn("title=X", fetchcmd.ffmpeg_repack_cmd(
            "in", "out", "X", "Y")[-4:])

    def test_mp3_fallback_encodes_320k(self):
        cmd = fetchcmd.ffmpeg_mp3_cmd("in.m4a", "out.mp3")
        self.assertIn("libmp3lame", cmd)
        self.assertEqual(cmd[cmd.index("-b:a") + 1], "320k")
        self.assertEqual(cmd[-1], "out.mp3")

    def test_ffprobe_asks_for_json(self):
        cmd = fetchcmd.ffprobe_cmd("file.m4a")
        self.assertIn("-print_format", cmd)
        self.assertEqual(cmd[cmd.index("-print_format") + 1], "json")
        self.assertEqual(cmd[-1], "file.m4a")


if __name__ == "__main__":
    unittest.main()

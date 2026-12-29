# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for safe cookie copying and atomic commit.

All cookie values here are INVENTED.
"""

import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import cookies

BASE_COOKIES = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-APISID-1\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tLOGIN_INFO\tINV-LOGIN-1\n"
    "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t1893456000\tSID\tINV-SID-1\n"
)

REFRESHED_COOKIES = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-APISID-1\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tLOGIN_INFO\tINV-LOGIN-2\n"
    "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t1893456000\tSID\tINV-SID-2\n"
    ".google.com\tTRUE\t/\tTRUE\t1893456000\tNID\tINV-NON-YT\n"
)

LOST_LOGIN_COOKIES = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-APISID-1\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tYSC\tINV-YSC\n"
)

FELIX_NEW_COOKIES = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINV-FRESH-NEW\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tLOGIN_INFO\tINV-FRESH-LOGIN\n"
)


class CookieCopyTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.secrets = os.path.join(self.dir, "secrets")
        self.work = os.path.join(self.dir, "work")
        os.makedirs(self.secrets, mode=0o700)
        os.makedirs(self.work, mode=0o700)
        self.orig = os.path.join(self.secrets, "cookies.txt")
        with open(self.orig, "w", encoding="utf-8") as f:
            f.write(BASE_COOKIES)
        os.chmod(self.orig, 0o600)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_prepare_copy_has_0600_mode_and_matches_orig(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        self.assertTrue(os.path.isfile(copy_path))
        self.assertEqual(os.stat(copy_path).st_mode & 0o777, 0o600)
        with open(copy_path, "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), BASE_COOKIES)
        self.assertEqual(fp, cookies.file_fingerprint(self.orig))

    def test_unchanged_copy_leaves_orig_untouched(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        ino_before = os.stat(self.orig).st_ino
        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "unchanged")
        self.assertEqual(os.stat(self.orig).st_ino, ino_before)

    def test_valid_refreshed_copy_replaces_orig_atomically(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        with open(copy_path, "w", encoding="utf-8") as f:
            f.write(REFRESHED_COOKIES)
        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "replaced")
        self.assertEqual(os.stat(self.orig).st_mode & 0o777, 0o600)
        with open(self.orig, "r", encoding="utf-8") as f:
            text = f.read()
        self.assertIn("INV-LOGIN-2", text)
        self.assertIn("#HttpOnly_.youtube.com", text)
        self.assertNotIn("INV-NON-YT", text)  # non-youtube cookie stripped

    def test_copy_without_login_info_never_replaces_orig(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        with open(copy_path, "w", encoding="utf-8") as f:
            f.write(LOST_LOGIN_COOKIES)
        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "login_lost")
        with open(self.orig, "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), BASE_COOKIES)

    def test_truncated_copy_never_replaces_orig(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        with open(copy_path, "w", encoding="utf-8") as f:
            f.write("")  # simulates yt-dlp killed mid-write
        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "login_lost")
        with open(self.orig, "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), BASE_COOKIES)

    def test_newly_installed_orig_wins_and_is_not_overwritten(self):
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        # yt-dlp updates its copy...
        with open(copy_path, "w", encoding="utf-8") as f:
            f.write(REFRESHED_COOKIES)
        # ...meanwhile the user installs a fresh cookie file!
        tmp = self.orig + ".new"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(FELIX_NEW_COOKIES)
        os.chmod(tmp, 0o600)
        os.replace(tmp, self.orig)

        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "orig_changed")
        with open(self.orig, "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), FELIX_NEW_COOKIES)

    def test_header_only_rewrite_is_treated_as_unchanged(self):
        # yt-dlp rewrites comment headers even when cookies did
        # not change; orig_path must not be replaced unnecessarily.
        copy_path, fp = cookies.prepare_cookie_copy(self.orig, self.work)
        ino_before = os.stat(self.orig).st_ino
        with open(copy_path, "w", encoding="utf-8") as f:
            f.write("# Netscape HTTP Cookie File\n# generated by yt-dlp\n"
                    + "\n".join(BASE_COOKIES.splitlines()[1:]) + "\n")
        outcome = cookies.commit_cookie_copy(self.orig, copy_path, fp)
        self.assertEqual(outcome, "unchanged")
        self.assertEqual(os.stat(self.orig).st_ino, ino_before)

    def test_cleanup_stale_copies_removes_dead_pid_and_keeps_live_pid(self):
        dead = os.path.join(self.work, "cookies.999999.txt")
        live = os.path.join(self.work, "cookies.%d.txt" % os.getpid())
        open(dead, "w").close()
        open(live, "w").close()
        removed = cookies.cleanup_stale_copies(self.work, force=False)
        self.assertEqual(removed, [dead])
        self.assertFalse(os.path.exists(dead))
        self.assertTrue(os.path.exists(live))
        # force=True (under FetchLock) cleans all except exclude_path
        removed2 = cookies.cleanup_stale_copies(self.work, force=True)
        self.assertEqual(removed2, [live])
        self.assertFalse(os.path.exists(live))


if __name__ == "__main__":
    unittest.main()

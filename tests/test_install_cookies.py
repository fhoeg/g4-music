# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for g4-install-cookies.

The script's logic is importable and needs no root: only main() checks
euid.  All cookie values here are INVENTED.
"""

import os
import sys
import tempfile
import unittest

TESTS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS)
import common  # noqa: E402

import layout

_SCRIPT = os.path.join(os.path.dirname(TESTS), "pi", "bin",
                       "g4-install-cookies")
mod = common.load_script("g4_install_cookies", _SCRIPT)

VALID = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tSID\tINVENTED-SID\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\t__Secure-3PAPISID\tINVENTED-APISID\n"
    ".google.com\tTRUE\t/\tTRUE\t0\tNID\tINVENTED-NID\n"
)

NO_APISID = (
    "# Netscape HTTP Cookie File\n"
    ".youtube.com\tTRUE\t/\tTRUE\t1893456000\tYSC\tINVENTED-YSC\n"
)


class InstallFromfile(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.secrets = os.path.join(self.dir, "secrets")
        self.target = os.path.join(self.secrets, "cookies.txt")
        self.uid, self.gid = os.getuid(), os.getgid()

    def tearDown(self):
        import shutil
        shutil.rmtree(self.dir, ignore_errors=True)

    def write_source(self, text, name="c.txt"):
        path = os.path.join(self.dir, name)
        with open(path, "w") as f:
            f.write(text)
        return path

    # --- missing target on first install ----------------------------------

    def test_first_install_with_missing_target_does_not_crash(self):
        source = self.write_source(VALID)
        kept, dropped = mod.install_from_file(source, self.target,
                                              self.uid, self.gid)
        self.assertEqual((kept, dropped), (2, 1))
        self.assertTrue(os.path.exists(self.target))
        self.assertFalse(os.path.exists(source))  # source deleted

    def test_junk_file_gives_readable_error_without_target(self):
        source = self.write_source("hello world\n")
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn("cookies.txt", str(ctx.exception))

    def test_missing_source_gives_readable_error(self):
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(os.path.join(self.dir, "nope"),
                                  self.target, self.uid, self.gid)
        self.assertIn("no such file", str(ctx.exception))

    # --- the same-file guard ----------------------------------------------

    def test_source_equal_to_existing_target_is_refused(self):
        source = self.write_source(VALID)
        mod.install_from_file(source, self.target, self.uid, self.gid)
        # Re-run with the installed file as the "source".
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(self.target, self.target, self.uid,
                                  self.gid)
        self.assertIn("already the installed cookie file", str(ctx.exception))

    # --- the install itself ------------------------------------------------

    def test_installed_file_mode_and_content(self):
        source = self.write_source(VALID)
        mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertEqual(oct(os.stat(self.target).st_mode & 0o777),
                         oct(0o600))
        with open(self.target) as f:
            text = f.read()
        self.assertIn("INVENTED-APISID", text)
        self.assertNotIn("INVENTED-NID", text)  # google cookie dropped
        self.assertTrue(text.startswith("# Netscape HTTP Cookie File"))

    def test_missing_apisid_is_refused_with_hint(self):
        source = self.write_source(NO_APISID)
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn("right YouTube channel", str(ctx.exception))
        # The file parsed as a cookie export, so it is deleted rather than left
        # readable in the SSH user's home directory.
        self.assertFalse(os.path.exists(source))

    def test_no_youtube_cookies_rejection_deletes_source(self):
        text = "# Netscape HTTP Cookie File\n"
        source = self.write_source(text)
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn("deleted", str(ctx.exception))
        self.assertFalse(os.path.exists(source))

    def test_junk_file_is_left_in_place(self):
        # Not a cookie export at all - probably not sensitive; the tool
        # must not delete the user's file silently, but must say so.
        source = self.write_source("hello world\n")
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn("left in place", str(ctx.exception))
        self.assertTrue(os.path.exists(source))

    # --- symlink hardening (Low findings) ----------------------------------

    def test_symlinked_secrets_dir_is_refused(self):
        real = os.path.join(self.dir, "elsewhere")
        os.mkdir(real)
        os.symlink(real, self.secrets)
        source = self.write_source(VALID)
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn("symlink", str(ctx.exception))

    def test_pre_planted_new_file_symlink_is_not_followed(self):
        os.mkdir(self.secrets)
        victim = os.path.join(self.dir, "victim")
        with open(victim, "w") as f:
            f.write("precious")
        os.symlink(victim, self.target + ".new")
        source = self.write_source(VALID)
        with self.assertRaises(mod.InstallError) as ctx:
            mod.install_from_file(source, self.target, self.uid, self.gid)
        self.assertIn(".new", str(ctx.exception))
        with open(victim) as f:
            self.assertEqual(f.read(), "precious")  # untouched
        os.remove(os.path.join(self.secrets, "cookies.txt.new"))

    def test_fractional_expiry_is_accepted(self):
        text = ("# Netscape HTTP Cookie File\n"
                ".youtube.com\tTRUE\t/\tTRUE\t1893456000.5\t"
                "__Secure-3PAPISID\tINVENTED-APISID\n")
        source = self.write_source(text)
        kept, _ = mod.install_from_file(source, self.target,
                                        self.uid, self.gid)
        self.assertEqual(kept, 1)


if __name__ == "__main__":
    unittest.main()

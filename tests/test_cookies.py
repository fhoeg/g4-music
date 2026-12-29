# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for cookie filtering.

All cookie values in these tests and in tests/fixtures/ are INVENTED.
Real cookie values must never appear anywhere in this repository
real cookies never enter the repository.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import cookies

FIXTURE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                       "fixtures", "cookies-sample.txt")

INVENTED_APISID = "INVENTED-SAPISID-VALUE-abc123"


def read_fixture():
    with open(FIXTURE, "r", encoding="utf-8") as f:
        return f.read()


class ParseTests(unittest.TestCase):
    def test_fixture_parses(self):
        parsed = cookies.parse(read_fixture())
        self.assertEqual(len(parsed), 9)

    def test_fields_are_kept(self):
        parsed = cookies.parse(read_fixture())
        login = cookies.find(parsed, "__Secure-3PAPISID")
        self.assertIsNotNone(login)
        self.assertEqual(login.value, INVENTED_APISID)
        self.assertEqual(login.domain, ".youtube.com")
        self.assertTrue(login.secure)
        self.assertTrue(login.include_subdomains)

    def test_httponly_prefixed_lines_are_cookies(self):
        parsed = cookies.parse(read_fixture())
        self.assertTrue(any(c.name == "VISITOR_INFO1_LIVE" and c.http_only
                            for c in parsed))

    def test_repr_never_shows_the_value(self):
        parsed = cookies.parse(read_fixture())
        text = " ".join(repr(c) for c in parsed)
        self.assertNotIn(INVENTED_APISID, text)

    def test_missing_header_is_rejected(self):
        with self.assertRaises(cookies.CookieFileError):
            cookies.parse(".youtube.com\tTRUE\t/\tTRUE\t0\tA\tB")

    def test_wrong_field_count_is_rejected(self):
        text = "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tname\n"
        with self.assertRaises(cookies.CookieFileError):
            cookies.parse(text)

    def test_non_numeric_expiry_is_rejected(self):
        text = ("# Netscape HTTP Cookie File\n"
                ".youtube.com\tTRUE\t/\tTRUE\tsoon\tname\tvalue\n")
        with self.assertRaises(cookies.CookieFileError):
            cookies.parse(text)

    def test_fractional_expiry_is_accepted(self):
        # Some exporters write decimal expiry timestamps (Low finding).
        text = ("# Netscape HTTP Cookie File\n"
                ".youtube.com\tTRUE\t/\tTRUE\t1893456000.5\tname\tvalue\n")
        parsed = cookies.parse(text)
        self.assertEqual(parsed[0].expires, "1893456000.5")

    def test_empty_lines_and_comments_are_skipped(self):
        parsed = cookies.parse("# Netscape HTTP Cookie File\n\n# note\n")
        self.assertEqual(parsed, [])


class FilterTests(unittest.TestCase):
    def test_only_youtube_cookies_survive(self):
        parsed = cookies.parse(read_fixture())
        kept = cookies.filter_youtube(parsed)
        names = sorted(c.name for c in kept)
        self.assertEqual(names, ["LOGIN_INFO", "SID",
                                 "VISITOR_INFO1_LIVE", "VISITOR_INFO1_LIVE",
                                 "YSC", "__Secure-1PAPISID",
                                 "__Secure-3PAPISID"])
        # The google.com and accounts.google.com cookies are gone.
        self.assertFalse(
            any("google.com" in c.domain and
                not cookies.is_youtube_domain(c.domain) for c in kept))

    def test_youtube_variants_are_all_kept(self):
        for domain in ("youtube.com", ".youtube.com", "www.youtube.com",
                       "music.youtube.com"):
            self.assertTrue(cookies.is_youtube_domain(domain), domain)

    def test_lookalike_domains_are_dropped(self):
        for domain in ("notyoutube.com", "youtube.com.evil.example",
                       "youtube.company.com", "google.com", ".google.com",
                       "accounts.youtube.com.evil.example"):
            self.assertFalse(cookies.is_youtube_domain(domain), domain)

    def test_dropped_count_matches_fixture(self):
        parsed = cookies.parse(read_fixture())
        self.assertEqual(len(parsed) - len(cookies.filter_youtube(parsed)), 2)

    def test_dropped_cookies_are_google_ones(self):
        parsed = cookies.parse(read_fixture())
        dropped = [c for c in parsed if not cookies.is_youtube_domain(c.domain)]
        self.assertEqual([c.domain for c in dropped],
                         [".google.com", ".accounts.google.com"])


class ApisidTests(unittest.TestCase):
    def test_apisid_is_found(self):
        parsed = cookies.filter_youtube(cookies.parse(read_fixture()))
        self.assertTrue(cookies.has_apisid(parsed))

    def test_apisid_missing_is_reported(self):
        text = ("# Netscape HTTP Cookie File\n"
                ".youtube.com\tTRUE\t/\tTRUE\t0\tYSC\tabc\n")
        self.assertFalse(cookies.has_apisid(cookies.parse(text)))


class RenderTests(unittest.TestCase):
    def test_roundtrip(self):
        parsed = cookies.parse(read_fixture())
        kept = cookies.filter_youtube(parsed)
        text = cookies.render(kept)
        reparsed = cookies.parse(text)
        self.assertEqual(len(reparsed), len(kept))
        for original, back in zip(kept, reparsed):
            self.assertEqual(original.name, back.name)
            self.assertEqual(original.value, back.value)
            self.assertEqual(original.domain, back.domain)

    def test_render_starts_with_a_header(self):
        text = cookies.render(cookies.filter_youtube(
            cookies.parse(read_fixture())))
        self.assertTrue(text.startswith("# Netscape HTTP Cookie File"))

    def test_cookie_header_shape(self):
        kept = cookies.filter_youtube(cookies.parse(read_fixture()))
        header = cookies.cookie_header(kept)
        self.assertIn("SID=INVENTED-SID-VALUE-0003", header)
        self.assertIn("; __Secure-3PAPISID=", header)
        self.assertNotIn("\t", header)


if __name__ == "__main__":
    unittest.main()

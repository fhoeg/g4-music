# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/config.py."""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import config


class ConfigTests(unittest.TestCase):
    def test_missing_file_returns_defaults(self):
        cfg = config.load_config("/nonexistent/g4music.conf")
        self.assertEqual(cfg.brand_account, "")
        self.assertFalse(cfg.signed_out)
        self.assertEqual(cfg.cache_limit_mb, 1000)
        self.assertEqual(cfg.min_free_mb, 700)
        self.assertEqual(cfg.prefetch, 2)
        self.assertEqual(cfg.max_fetches_per_hour, 40)
        self.assertTrue(cfg.playlist_save)
        self.assertEqual(cfg.max_fetches_per_day, 200)
        self.assertTrue(cfg.playlist_save)
        self.assertEqual(cfg.bind_host, "127.0.0.1")
        self.assertEqual(cfg.bind_port, 8081)

    def test_shipped_default_config_parses(self):
        path = os.path.join(common.ROOT, "pi", "etc", "g4music.conf")
        cfg = config.load_config(path)
        self.assertEqual(cfg.brand_account, "")
        self.assertFalse(cfg.signed_out)
        self.assertEqual(cfg.cache_limit_mb, 1000)
        self.assertEqual(cfg.prefetch, 2)
        self.assertEqual(cfg.max_fetches_per_hour, 40)
        self.assertTrue(cfg.playlist_save)

    def test_partial_config_overrides_only_given_keys(self):
        with tempfile.NamedTemporaryFile("w", delete=False) as f:
            f.write(
                "[server]\n"
                "brand_account = 100000000000000000001\n"
                "signed_out = yes\n"
                "cache_limit_mb = 500\n"
                "prefetch = 1\n"
                "playlist_save = no\n"
            )
            path = f.name
        try:
            cfg = config.load_config(path)
            self.assertEqual(cfg.brand_account, "100000000000000000001")
            self.assertTrue(cfg.signed_out)
            self.assertEqual(cfg.cache_limit_mb, 500)
            self.assertEqual(cfg.cache_limit_bytes, 500 * 1024 * 1024)
            self.assertEqual(cfg.prefetch, 1)
            self.assertEqual(cfg.max_fetches_per_hour, 40)
            self.assertFalse(cfg.playlist_save)
        finally:
            os.remove(path)

    def test_invalid_values_raise_config_error(self):
        bad_cases = [
            "[server]\ncache_limit_mb = nope\n",
            "[server]\nprefetch = 99\n",
            "[server]\nmax_fetches_per_hour = 0\n",
            "[server]\nbrand_account = bad id with spaces\n",
            "[server]\nsigned_out = maybe\n",
            "not valid ini at all\n",
        ]
        for text in bad_cases:
            with tempfile.NamedTemporaryFile("w", delete=False) as f:
                f.write(text)
                path = f.name
            try:
                with self.assertRaises(config.ConfigError):
                    config.load_config(path)
            finally:
                os.remove(path)


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for the MP4 box-order checker.

The fixtures are tiny fake files built here from box bytes; no real
media is needed.  Real published files are checked on the Pi by
g4-verify.
"""

import os
import struct
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import mp4check


def box(box_type, payload=b"", size=None):
    """Build one top-level box as bytes."""
    if size is None:
        size = 8 + len(payload)
    return struct.pack(">I", size) + box_type.encode("latin-1") + payload


def box64(box_type, payload=b""):
    """One box with a 64-bit size (size field == 1)."""
    size = 16 + len(payload)
    return (struct.pack(">I", 1) + box_type.encode("latin-1")
            + struct.pack(">Q", size) + payload)


FTYP = box("ftyp", b"M4A isom")
MOOV = box("moov", b"fake-movie-atom")
MDAT = box("mdat", b"fake-audio-payload" * 4)
MOOF = box("moof", b"fake-fragment-header")
FREE = box("free", b"")


class GoodFiles(unittest.TestCase):
    def test_fast_start_file_is_ok(self):
        result = mp4check.check_bytes(FTYP + MOOV + MDAT)
        self.assertTrue(result.ok)
        self.assertTrue(result.moov_before_mdat)
        self.assertEqual(result.types, ["ftyp", "moov", "mdat"])

    def test_file_without_mdat_is_ok(self):
        # A tiny file may have no mdat at all; nothing to compare.
        result = mp4check.check_bytes(FTYP + MOOV)
        self.assertTrue(result.ok)
        self.assertIsNone(result.moov_before_mdat)

    def test_sizes_and_offsets_are_reported(self):
        result = mp4check.check_bytes(FTYP + MOOV + MDAT)
        self.assertEqual([b.size for b in result.boxes],
                         [len(FTYP), len(MOOV), len(MDAT)])
        self.assertEqual(result.boxes[2].offset, len(FTYP) + len(MOOV))

    def test_64bit_size_box_is_walked(self):
        data = FTYP + box64("mdat", b"x" * 100) + MOOV
        result = mp4check.check_bytes(data)
        self.assertFalse(result.ok)  # moov comes after mdat here
        self.assertIn("mdat", result.types)

    def test_free_boxes_are_tolerated(self):
        result = mp4check.check_bytes(FTYP + FREE + MOOV + MDAT)
        self.assertTrue(result.ok)


class BadFiles(unittest.TestCase):
    def test_mdat_before_moov_fails(self):
        result = mp4check.check_bytes(FTYP + MDAT + MOOV)
        self.assertFalse(result.ok)
        self.assertFalse(result.moov_before_mdat)
        self.assertTrue(any("mdat" in p for p in result.problems))

    def test_moof_fails(self):
        result = mp4check.check_bytes(FTYP + MOOV + MOOF + MDAT)
        self.assertFalse(result.ok)
        self.assertTrue(any("moof" in p for p in result.problems))

    def test_only_moof_problem_does_not_mention_order(self):
        result = mp4check.check_bytes(FTYP + MOOF)
        self.assertFalse(result.ok)
        self.assertTrue(any("moof" in p for p in result.problems))
        self.assertFalse(any("mdat" in p for p in result.problems))

    def test_missing_ftyp_is_reported(self):
        result = mp4check.check_bytes(MOOV + MDAT)
        self.assertFalse(result.ok)
        self.assertTrue(any("ftyp" in p for p in result.problems))


class BrokenFiles(unittest.TestCase):
    def test_truncated_file_raises(self):
        data = FTYP + MOOV[:5]
        with self.assertRaises(mp4check.Mp4Error):
            mp4check.check_bytes(data)

    def test_impossible_box_size_raises(self):
        data = struct.pack(">I", 4) + b"mdat"
        with self.assertRaises(mp4check.Mp4Error):
            mp4check.check_bytes(data)

    def test_box_extending_past_end_raises(self):
        data = FTYP + struct.pack(">I", 10_000) + b"mdat"
        with self.assertRaises(mp4check.Mp4Error):
            mp4check.check_bytes(data)

    def test_empty_file_raises(self):
        with self.assertRaises(mp4check.Mp4Error):
            mp4check.check_bytes(b"")

    def test_zero_size_means_to_end_of_file(self):
        # size 0 is legal and means "this box runs to the end of the
        # file", so the walk must stop there, not read past it.
        data = FTYP + MOOV + struct.pack(">I", 0) + b"mdat"
        result = mp4check.check_bytes(data)
        self.assertEqual(result.types, ["ftyp", "moov", "mdat"])
        self.assertTrue(result.ok)


if __name__ == "__main__":
    unittest.main()

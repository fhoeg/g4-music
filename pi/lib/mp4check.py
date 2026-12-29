# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Check the order of top-level boxes in an MP4 file.

Standard library only.

What g4-fetch needs to know:
- `moov` must come before `mdat` (QuickTime "Fast Start"; iTunes can then
  start playing while the file is still arriving),
- there must be no `moof` (a fragmented MP4, which QuickTime 7 cannot read).
"""

import io
import struct


class Mp4Error(ValueError):
    """Raised when the file cannot be walked at all (truncated, mad sizes)."""


class Box(object):
    __slots__ = ("type", "offset", "size")

    def __init__(self, box_type, offset, size):
        self.type = box_type
        self.offset = offset
        self.size = size

    def __repr__(self):
        return "<Box %s at %d size %d>" % (self.type, self.offset, self.size)


class Mp4Result(object):
    def __init__(self, boxes, problems):
        self.boxes = boxes
        self.problems = problems

    @property
    def ok(self):
        return not self.problems

    @property
    def types(self):
        return [b.type for b in self.boxes]

    @property
    def moov_before_mdat(self):
        """None when there is no moov/mdat pair to compare."""
        return moov_before_mdat(self.boxes)

    def __repr__(self):
        return "<Mp4Result ok=%s types=%s>" % (self.ok, self.types)


def check_file(path):
    """Walk the top-level boxes of a real file."""
    with open(path, "rb") as f:
        return _check(f)


def check_bytes(data):
    """Walk the top-level boxes of an in-memory MP4 (used by the tests)."""
    return _check(io.BytesIO(data))


def _check(f):
    f.seek(0, io.SEEK_END)
    total = f.tell()
    f.seek(0)
    if total < 8:
        raise Mp4Error("file is too small to be an MP4 (%d bytes)" % total)

    boxes = []
    problems = []
    pos = 0
    while pos < total:
        f.seek(pos)
        header = f.read(8)
        if len(header) < 8:
            raise Mp4Error("truncated box header at offset %d" % pos)
        size = struct.unpack(">I", header[:4])[0]
        box_type = header[4:8].decode("latin-1")
        header_len = 8
        if size == 1:
            ext = f.read(8)
            if len(ext) < 8:
                raise Mp4Error("truncated 64-bit size at offset %d" % pos)
            size = struct.unpack(">Q", ext)[0]
            header_len = 16
        elif size == 0:
            # "box extends to end of file"
            size = total - pos
        if size < header_len:
            raise Mp4Error("impossible box size %d for %r at offset %d"
                           % (size, box_type, pos))
        if pos + size > total:
            raise Mp4Error("box %r at offset %d claims %d bytes but the file "
                           "ends after %d" % (box_type, pos, size, total))
        boxes.append(Box(box_type, pos, size))
        pos += size

    if not boxes:
        problems.append("no MP4 boxes found")
    if any(b.type == "moof" for b in boxes):
        problems.append("fragmented MP4: found a moof box "
                        "(QuickTime 7 cannot read this)")
    if not boxes or boxes[0].type != "ftyp":
        problems.append("file does not start with an ftyp box")
    order = moov_before_mdat(boxes)
    if order is False:
        problems.append("mdat comes before moov (no Fast Start); "
                        "the file must be repackaged with +faststart")
    return Mp4Result(boxes, problems)


def moov_before_mdat(boxes):
    """True when moov precedes mdat, False when it does not, None if absent."""
    moov = [b.offset for b in boxes if b.type == "moov"]
    mdat = [b.offset for b in boxes if b.type == "mdat"]
    if not moov or not mdat:
        return None
    return min(moov) < min(mdat)

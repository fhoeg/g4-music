# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Build and write .m3u and .pls playlist files.

Standard library only.  g4-fetch publishes one URL per
playlist so iTunes on the iMac can open the stream by clicking a link.
"""

import os


def render_m3u(entries):
    """entries: list of (url, title, duration_seconds).  Returns text."""
    lines = ["#EXTM3U"]
    for url, title, duration in entries:
        lines.append("#EXTINF:%d,%s" % (int(duration), title))
        lines.append(url)
    return "\n".join(lines) + "\n"


def render_pls(entries):
    """entries: list of (url, title, duration_seconds).  Returns text."""
    lines = ["[playlist]"]
    for n, (url, title, duration) in enumerate(entries, 1):
        lines.append("File%d=%s" % (n, url))
        lines.append("Title%d=%s" % (n, title))
        lines.append("Length%d=%d" % (n, int(duration)))
    lines.append("NumberOfEntries=%d" % len(entries))
    lines.append("Version=2")
    return "\n".join(lines) + "\n"


def write_pair(directory, stem, url, title, duration_seconds):
    """Write <stem>.m3u and <stem>.pls and return both file paths."""
    paths = []
    for ext, text in ((".m3u", render_m3u([(url, title, duration_seconds)])),
                      (".pls", render_pls([(url, title, duration_seconds)]))):
        path = os.path.join(directory, stem + ext)
        tmp = path + ".part"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
        paths.append(path)
    return paths

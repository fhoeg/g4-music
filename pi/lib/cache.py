# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Media cache management: .json metadata, covers, LRU eviction, audit.

Standard library only.  Rules:
- Files stay in media/: <ID>.m4a, .m3u, .pls, .jpg (cover), .json (metadata).
- Limit 1 GB (configurable) and at least 700 MB free on the card.
- Oldest "last wanted" goes first; current/queued songs and songs wanted
  within the last hour are never deleted.
- "Last wanted" is the modification time of <ID>.json, so the audio file
  never changes during playback.  Legacy files without .json stay valid.
"""

import json
import os
import re
import shutil
import time
import urllib.request

import ids

TRACK_SUFFIXES = (
    ".m4a", ".m3u", ".pls", ".jpg", ".json",
    ".mp3", "-mp3.m3u", "-mp3.pls",
)

ALLOWED_META_KEYS = (
    "id", "title", "artist", "album", "duration", "itag", "kbps", "size",
)

_ALLOWED_MEDIA_RE = re.compile(
    r"\A([A-Za-z0-9_-]{11})(?:\.(?:m4a|m3u|pls|jpg|json|mp3)|-mp3\.(?:m3u|pls))\Z"
)

_EXTINF_RE = re.compile(r"^#EXTINF:(-?\d+),(.*)$")

_COVER_MAX_BYTES = 2 * 1024 * 1024
_COVER_VARIANTS = ("maxresdefault.jpg", "mqdefault.jpg")
_COVER_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0"
)


def track_files(media_dir, video_id):
    """All possible file paths belonging to one video ID."""
    return [os.path.join(media_dir, video_id + suf) for suf in TRACK_SUFFIXES]


def sanitize_meta(video_id, raw_meta):
    """Build a fixed-field clean metadata dict for <ID>.json."""
    out = {"id": video_id}
    if not isinstance(raw_meta, dict):
        return out
    for key in ("title", "artist", "album", "itag"):
        val = raw_meta.get(key)
        if val is not None:
            cleaned = ids.clean_text(val)
            if cleaned:
                out[key] = cleaned
    for key in ("duration", "kbps", "size"):
        val = raw_meta.get(key)
        if isinstance(val, (int, float)) and not isinstance(val, bool) and val >= 0:
            out[key] = int(round(val))
    return out


def _read_m3u_fallback(m3u_path):
    """Extract (title, duration) from a step 1 .m3u file if present."""
    try:
        with open(m3u_path, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                m = _EXTINF_RE.match(line.strip())
                if m:
                    dur = int(m.group(1))
                    title = ids.clean_text(m.group(2))
                    return title, (dur if dur >= 0 else None)
    except OSError:
        pass
    return "", None


class CacheEntry(object):
    __slots__ = ("video_id", "total_bytes", "last_wanted")

    def __init__(self, video_id, total_bytes, last_wanted):
        self.video_id = video_id
        self.total_bytes = total_bytes
        self.last_wanted = last_wanted


class CacheManager(object):
    """Manage /var/lib/g4music/media/ within size and free-space limits."""

    def __init__(self, media_dir, limit_bytes=1000 * 1024 * 1024,
                 min_free_bytes=700 * 1024 * 1024, protect_seconds=3600,
                 free_bytes_fn=None):
        self.media_dir = media_dir
        self.limit_bytes = int(limit_bytes)
        self.min_free_bytes = int(min_free_bytes)
        self.protect_seconds = float(protect_seconds)
        self._free_bytes_fn = free_bytes_fn

    def m4a_path(self, video_id):
        return os.path.join(self.media_dir, video_id + ".m4a")

    def json_path(self, video_id):
        return os.path.join(self.media_dir, video_id + ".json")

    def jpg_path(self, video_id):
        return os.path.join(self.media_dir, video_id + ".jpg")

    def m3u_path(self, video_id):
        return os.path.join(self.media_dir, video_id + ".m3u")

    def has_track(self, video_id):
        if not ids.is_video_id(video_id):
            return False
        return os.path.isfile(self.m4a_path(video_id))

    def has_cover(self, video_id):
        if not ids.is_video_id(video_id):
            return False
        p = self.jpg_path(video_id)
        try:
            return os.path.isfile(p) and os.path.getsize(p) > 0
        except OSError:
            return False

    def cached_ids(self):
        """Set of all valid video IDs currently present as .m4a in media/."""
        out = set()
        if not os.path.isdir(self.media_dir):
            return out
        try:
            names = os.listdir(self.media_dir)
        except OSError:
            return out
        for name in names:
            if name.endswith(".m4a"):
                vid = name[:-4]
                if ids.is_video_id(vid):
                    out.add(vid)
        return out

    def get_track_info(self, video_id):
        """Return metadata dict for a cached track, or None if not cached.

        Works for both step 2 tracks (with .json) and step 1 tracks
        (without .json).
        """
        if not self.has_track(video_id):
            return None
        m4a = self.m4a_path(video_id)
        try:
            actual_size = os.path.getsize(m4a)
        except OSError:
            return None

        meta = {}
        jp = self.json_path(video_id)
        if os.path.isfile(jp):
            try:
                with open(jp, "r", encoding="utf-8") as f:
                    loaded = json.load(f)
                if isinstance(loaded, dict):
                    meta = sanitize_meta(video_id, loaded)
            except (OSError, ValueError):
                meta = {}
        else:
            # Legacy file without .json: derive what we can from .m3u.
            title, dur = _read_m3u_fallback(self.m3u_path(video_id))
            meta = {"id": video_id}
            if title:
                meta["title"] = title
            if dur is not None:
                meta["duration"] = dur

        meta["id"] = video_id
        meta["size"] = actual_size
        meta["url"] = "/media/%s.m4a" % video_id
        if os.path.isfile(self.m3u_path(video_id)):
            meta["m3u_url"] = "/media/%s.m3u" % video_id
        if self.has_cover(video_id):
            meta["cover_url"] = "/media/%s.jpg" % video_id
        return meta

    def write_meta(self, video_id, raw_meta):
        """Atomically write <ID>.json (mode 0644) with allowed fields only."""
        if not ids.is_video_id(video_id):
            raise ids.VideoIdError("invalid video ID")
        os.makedirs(self.media_dir, exist_ok=True)
        meta = sanitize_meta(video_id, raw_meta)
        dst = self.json_path(video_id)
        tmp = dst + ".part.%d" % os.getpid()
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(meta, f, ensure_ascii=False, sort_keys=True)
            f.write("\n")
        os.chmod(tmp, 0o644)
        os.replace(tmp, dst)
        return dst

    def touch(self, video_id, now=None):
        """Record 'last wanted' on <ID>.json without modifying <ID>.m4a."""
        if not self.has_track(video_id):
            return False
        ts = time.time() if now is None else float(now)
        jp = self.json_path(video_id)
        if not os.path.isfile(jp):
            info = self.get_track_info(video_id) or {"id": video_id}
            self.write_meta(video_id, info)
        try:
            os.utime(jp, (ts, ts))
        except OSError:
            return False
        return True

    def delete_track(self, video_id):
        """Remove all files for video_id from media/."""
        if not ids.is_video_id(video_id):
            return False
        removed = False
        for path in track_files(self.media_dir, video_id):
            try:
                os.remove(path)
                removed = True
            except FileNotFoundError:
                pass
            except OSError:
                pass
        return removed

    def list_entries(self):
        """Return CacheEntry list for all cached tracks."""
        entries = []
        for vid in sorted(self.cached_ids()):
            total = 0
            for path in track_files(self.media_dir, vid):
                try:
                    total += os.path.getsize(path)
                except OSError:
                    pass
            jp = self.json_path(vid)
            m4a = self.m4a_path(vid)
            try:
                last_wanted = (os.path.getmtime(jp) if os.path.isfile(jp)
                               else os.path.getmtime(m4a))
            except OSError:
                last_wanted = 0.0
            entries.append(CacheEntry(vid, total, last_wanted))
        return entries

    def total_bytes(self):
        return sum(e.total_bytes for e in self.list_entries())

    def track_count(self):
        return len(self.cached_ids())

    def free_bytes(self):
        if self._free_bytes_fn is not None:
            return int(self._free_bytes_fn())
        os.makedirs(self.media_dir, exist_ok=True)
        return int(shutil.disk_usage(self.media_dir).free)

    def enforce_limits(self, protected_ids=(), now=None):
        """Delete oldest unprotected songs until under limit and free floor.

        Protected songs:
        - any ID in protected_ids (current and queued songs),
        - any song wanted within the last `protect_seconds` (default 1 hour).

        Returns the list of deleted video IDs, in deletion order.
        """
        ts = time.time() if now is None else float(now)
        protected = set(protected_ids or ())
        entries = self.list_entries()
        total = sum(e.total_bytes for e in entries)
        free = self.free_bytes()

        evictable = [
            e for e in entries
            if e.video_id not in protected
            and (ts - e.last_wanted) >= self.protect_seconds
        ]
        evictable.sort(key=lambda e: (e.last_wanted, e.video_id))

        deleted = []
        for entry in evictable:
            if total <= self.limit_bytes and free >= self.min_free_bytes:
                break
            self.delete_track(entry.video_id)
            total -= entry.total_bytes
            free += entry.total_bytes
            deleted.append(entry.video_id)
        return deleted

    def has_space_for_fetch(self, protected_ids=(), now=None):
        """Enforce limits and return True if free space meets min_free_bytes."""
        self.enforce_limits(protected_ids=protected_ids, now=now)
        return self.free_bytes() >= self.min_free_bytes

    def fetch_cover(self, video_id, timeout=10, opener=None):
        """Download JPEG cover for video_id into media/<ID>.jpg if missing.

        Tries https://i.ytimg.com/vi/<ID>/maxresdefault.jpg (1280x720) first,
        falling back to mqdefault.jpg.  Enforces HTTP 200, JPEG header, and
        _COVER_MAX_BYTES size cap.  Returns True on success, False otherwise;
        never raises.
        """
        if not ids.is_video_id(video_id):
            return False
        if self.has_cover(video_id):
            return True

        open_fn = opener or urllib.request.urlopen
        data = None
        for variant in _COVER_VARIANTS:
            url = "https://i.ytimg.com/vi/%s/%s" % (video_id, variant)
            req = urllib.request.Request(
                url, headers={"User-Agent": _COVER_USER_AGENT})
            try:
                resp = open_fn(req, timeout=timeout)
                try:
                    status = getattr(resp, "status", 200)
                    if status != 200:
                        continue
                    candidate = resp.read(_COVER_MAX_BYTES + 1)
                finally:
                    close_fn = getattr(resp, "close", None)
                    if close_fn:
                        close_fn()
            except Exception:
                continue

            if not candidate or len(candidate) > _COVER_MAX_BYTES:
                continue
            # Verify JPEG magic bytes (SOI marker + marker start).
            if not candidate.startswith(b"\xff\xd8\xff"):
                continue
            data = candidate
            break

        if data is None:
            return False

        os.makedirs(self.media_dir, exist_ok=True)
        dst = self.jpg_path(video_id)
        tmp = dst + ".part.%d" % os.getpid()
        try:
            with open(tmp, "wb") as f:
                f.write(data)
            os.chmod(tmp, 0o644)
            os.replace(tmp, dst)
        except OSError:
            try:
                os.remove(tmp)
            except OSError:
                pass
            return False
        return True


def audit_media_dir(media_dir, limit_mb):
    """Check media_dir against cache rules (used by g4-verify).

    Returns (ok, problems_list, total_bytes).
    Rules checked:
    - no symlinks or subdirectories inside media_dir,
    - every file matches an allowed <11-char-ID>.<ext> name,
    - total size <= limit_mb MiB.
    """
    problems = []
    if not os.path.isdir(media_dir):
        return False, ["media directory does not exist"], 0
    total = 0
    for name in sorted(os.listdir(media_dir)):
        path = os.path.join(media_dir, name)
        if os.path.islink(path):
            problems.append("symlink in media dir: %s" % name)
            continue
        if os.path.isdir(path):
            problems.append("subdirectory in media dir: %s" % name)
            continue
        if not _ALLOWED_MEDIA_RE.match(name):
            problems.append("unexpected file in media dir: %s" % name)
        try:
            total += os.path.getsize(path)
        except OSError:
            pass
    limit_bytes = int(limit_mb) * 1024 * 1024
    if total > limit_bytes:
        problems.append(
            "cache size %d bytes exceeds limit %d MB" % (total, limit_mb))
    return (not problems), problems, total

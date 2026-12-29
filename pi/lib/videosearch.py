# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""YouTube video search, channel search, channel lists, and thumbnails
without cookies.

Standard library only.
- Runs yt-dlp as a separate subprocess (no cookies, ever).
- Serializes YouTube list requests (one at a time) with a 30-second timeout.
- Enforces an independent hourly cap (60/hour) that returns `paused` without
  pausing G4 Music; real YouTube rate limits (429 / bot check) still pause
  everything via `on_rate_limited`.
- Caches list pages in memory for 10 minutes and drops repeats across cached
  earlier pages.
- Leaves out live streams and entries without a valid duration; videos over
  the duration limit (3 hours) are returned with `playable: False`.
- Copies only fixed allowlists of fields (never passes raw yt-dlp dicts or
  signed URLs through).
- Fetches video thumbnails (i.ytimg.com) and remembered channel avatars
  (yt3.googleusercontent.com / yt3.ggpht.com) over HTTPS without redirects,
  <= 64 KB, JPEG header check, 5 s timeout, up to 6 in parallel, 300-entry
  in-memory LRU cache, and none while paused.
"""

import calendar
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
import http.client
import json
import os
import re
import signal
import ssl
import subprocess
import threading
import time
from urllib.parse import urlsplit

import fetchcmd
import ids
import layout
import ytdata

SEARCH_PAGE_SIZE = 20
CHANNEL_PAGE_SIZE = 30
MAX_SEARCH_PAGES = 5
MAX_CHANNEL_PAGES = 10
MAX_REQUESTS_PER_HOUR = 60

THUMB_TIMEOUT_SECONDS = 5.0
THUMB_MAX_BYTES = 64 * 1024
THUMB_MAX_CONCURRENT = 6
THUMB_CACHE_MAX = 300
AVATAR_URL_CACHE_MAX = 500
LIST_CACHE_MAX = 128

VIDEO_THUMB_HOST = "i.ytimg.com"
ALLOWED_CHANNEL_AVATAR_HOSTS = (
    "yt3.googleusercontent.com",
    "yt3.ggpht.com",
)

_CHANNEL_URL_RE = re.compile(r"/channel/(UC[A-Za-z0-9_-]{22})(?:[/?#]|$)")
_UPLOAD_DATE_RE = re.compile(r"\A(\d{4})(\d{2})(\d{2})\Z")


def format_approximate_age(item, now=None):
    """Format yt-dlp approximate date fields as '5 days ago', or None."""
    if not isinstance(item, dict):
        return None
    ts = None
    for key in ("timestamp", "release_timestamp"):
        val = item.get(key)
        if isinstance(val, (int, float)) and not isinstance(val, bool) and val > 0:
            ts = float(val)
            break
    if ts is None:
        ud = item.get("upload_date")
        if isinstance(ud, str):
            m = _UPLOAD_DATE_RE.match(ud.strip())
            if m:
                try:
                    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
                    ts = float(calendar.timegm((y, mo, d, 0, 0, 0)))
                except (ValueError, OverflowError):
                    ts = None
    if ts is None:
        return None

    ref = float(time.time() if now is None else now)
    delta = ref - ts
    if delta < 0.0:
        delta = 0.0

    if delta < 3600.0:
        return "today"
    if delta < 86400.0:
        hours = int(delta // 3600.0)
        return "1 hour ago" if hours == 1 else "%d hours ago" % hours
    days = int(delta // 86400.0)
    if days < 7:
        return "1 day ago" if days == 1 else "%d days ago" % days
    if days < 30:
        weeks = max(1, days // 7)
        return "1 week ago" if weeks == 1 else "%d weeks ago" % weeks
    if days < 365:
        months = max(1, days // 30)
        return "1 month ago" if months == 1 else "%d months ago" % months
    years = max(1, days // 365)
    return "1 year ago" if years == 1 else "%d years ago" % years


def validate_thumb_url(url, allowed_hosts):
    """Validate an HTTPS thumbnail URL against an exact host allowlist."""
    if not isinstance(url, str) or not url or len(url) > 2048:
        raise ValueError("invalid thumbnail URL")
    if any(ord(ch) <= 0x20 or ord(ch) == 0x7F for ch in url):
        raise ValueError("thumbnail URL contains control characters")
    try:
        parts = urlsplit(url)
    except ValueError:
        raise ValueError("malformed thumbnail URL")
    if parts.scheme.lower() != "https":
        raise ValueError("thumbnail URL must use https")
    if parts.username or parts.password:
        raise ValueError("thumbnail URL must not contain credentials")
    try:
        port = parts.port
    except ValueError:
        raise ValueError("invalid port in thumbnail URL")
    if port is not None and port != 443:
        raise ValueError("non-standard port in thumbnail URL")
    host = (parts.hostname or "").lower().rstrip(".")
    if host not in allowed_hosts:
        raise ValueError("thumbnail host not allowed")
    return parts


def video_thumb_url(video_id):
    """Fixed HTTPS thumbnail URL for a validated 11-char YouTube video ID."""
    if not ids.is_video_id(video_id):
        raise ids.VideoIdError("invalid video ID")
    return "https://%s/vi/%s/default.jpg" % (VIDEO_THUMB_HOST, video_id)


def _normalize_avatar_url(raw_url):
    if not isinstance(raw_url, str):
        return None
    u = raw_url.strip()
    if u.startswith("//"):
        u = "https:" + u
    try:
        validate_thumb_url(u, ALLOWED_CHANNEL_AVATAR_HOSTS)
    except ValueError:
        return None
    return u


def _pick_channel_avatar_url(item):
    """Choose a small allowed avatar URL from a yt-dlp channel entry, or None."""
    cands = []
    thumbs = item.get("thumbnails")
    if isinstance(thumbs, list):
        for t in thumbs:
            if isinstance(t, dict):
                u = _normalize_avatar_url(t.get("url"))
                if u:
                    w = t.get("width")
                    w_val = int(w) if isinstance(w, int) and w > 0 else 9999
                    cands.append((abs(w_val - 120), w_val, u))
    single = _normalize_avatar_url(item.get("thumbnail"))
    if single:
        cands.append((5000, 9999, single))
    if not cands:
        return None
    cands.sort(key=lambda x: (x[0], x[1]))
    return cands[0][2]


def _extract_videos_with_raw_count(raw_data,
                                   max_duration=fetchcmd.VIDEO_MAX_DURATION,
                                   default_channel=None,
                                   default_channel_id=None,
                                   exclude_ids=None,
                                   now=None):
    """Extract clean video list and raw entry count from yt-dlp JSON."""
    if not isinstance(raw_data, dict):
        raise ytdata.YtDataError("youtube_changed")
    entries = raw_data.get("entries")
    if entries is None:
        return [], 0
    if not isinstance(entries, list):
        raise ytdata.YtDataError("youtube_changed")

    raw_count = len(entries)
    clean_default_ch = ids.clean_text(default_channel) if default_channel else ""
    clean_default_cid = (
        default_channel_id if ids.is_channel_id(default_channel_id) else None
    )

    seen = set(exclude_ids or ())
    videos = []
    for item in entries:
        if not isinstance(item, dict):
            continue
        vid = item.get("id")
        if not ids.is_video_id(vid) or vid in seen:
            continue

        # Leave out live streams and upcoming premieres.
        if item.get("is_live") is True:
            continue
        live_status = str(item.get("live_status") or "").lower()
        if live_status in ("is_live", "is_upcoming"):
            continue

        # Leave out entries without a valid positive length.
        dur = item.get("duration")
        if (not isinstance(dur, (int, float))
                or isinstance(dur, bool)
                or dur <= 0):
            continue

        playable = (max_duration is None or dur <= max_duration)

        seen.add(vid)
        title = ids.clean_text(item.get("title")) or vid
        entry = {
            "id": vid,
            "title": title,
            "duration": int(round(dur)),
            "playable": bool(playable),
        }

        channel = ids.clean_text(
            item.get("channel") or item.get("uploader") or ""
        ) or clean_default_ch
        if channel:
            entry["channel"] = channel

        cid = item.get("channel_id")
        if not ids.is_channel_id(cid):
            cid = item.get("uploader_id")
        if not ids.is_channel_id(cid):
            cid = clean_default_cid
        if cid:
            entry["channel_id"] = cid

        views = item.get("view_count")
        if (isinstance(views, (int, float))
                and not isinstance(views, bool)
                and views >= 0):
            entry["views"] = int(views)

        age = format_approximate_age(item, now=now)
        if age:
            entry["age"] = age

        videos.append(entry)
    return videos, raw_count


def extract_video_search_results(raw_data,
                                 max_duration=fetchcmd.VIDEO_MAX_DURATION,
                                 default_channel=None,
                                 default_channel_id=None,
                                 exclude_ids=None,
                                 now=None):
    """Extract clean video search results from yt-dlp --dump-single-json output."""
    videos, _ = _extract_videos_with_raw_count(
        raw_data,
        max_duration=max_duration,
        default_channel=default_channel,
        default_channel_id=default_channel_id,
        exclude_ids=exclude_ids,
        now=now,
    )
    return videos


def _extract_channel_id_from_item(item):
    for key in ("channel_id", "id", "uploader_id"):
        val = item.get(key)
        if ids.is_channel_id(val):
            return val
    for key in ("channel_url", "url"):
        u = item.get(key)
        if isinstance(u, str):
            m = _CHANNEL_URL_RE.search(u)
            if m and ids.is_channel_id(m.group(1)):
                return m.group(1)
    return None


def extract_channel_search_results(raw_data, exclude_ids=None):
    """Extract (channels, avatar_urls, raw_count) from yt-dlp channel search JSON."""
    if not isinstance(raw_data, dict):
        raise ytdata.YtDataError("youtube_changed")
    entries = raw_data.get("entries")
    if entries is None:
        return [], {}, 0
    if not isinstance(entries, list):
        raise ytdata.YtDataError("youtube_changed")

    raw_count = len(entries)
    seen = set(exclude_ids or ())
    channels = []
    avatars = {}
    for item in entries:
        if not isinstance(item, dict):
            continue
        cid = _extract_channel_id_from_item(item)
        if not cid or cid in seen:
            continue
        seen.add(cid)

        title = ids.clean_text(
            item.get("title") or item.get("channel") or item.get("uploader") or ""
        ) or cid
        entry = {
            "id": cid,
            "title": title,
        }
        subs = item.get("channel_follower_count")
        if subs is None:
            subs = item.get("subscriber_count")
        if (isinstance(subs, (int, float))
                and not isinstance(subs, bool)
                and subs >= 0):
            entry["subscribers"] = int(subs)

        avatar = _pick_channel_avatar_url(item)
        if avatar:
            avatars[cid] = avatar

        channels.append(entry)
    return channels, avatars, raw_count


def _extract_channel_title(raw_data, channel_id):
    if isinstance(raw_data, dict):
        for key in ("channel", "uploader"):
            name = ids.clean_text(raw_data.get(key))
            if name:
                return name
        title = ids.clean_text(raw_data.get("title"))
        if title:
            for suffix in (" - Videos", " - videos"):
                if title.endswith(suffix) and len(title) > len(suffix):
                    title = title[:-len(suffix)].strip()
                    break
            if title:
                return title
    return channel_id


def _copy_items(items):
    return [dict(v) for v in items]


def _default_thumb_conn_factory(host, port, timeout, ssl_ctx):
    return http.client.HTTPSConnection(
        host, port=port or 443, timeout=timeout, context=ssl_ctx)


class ThumbFetcher(object):
    """Strict HTTPS thumbnail fetcher: no redirects, <= 64 KB, JPEG check."""

    def __init__(self, conn_factory=None, timeout=THUMB_TIMEOUT_SECONDS,
                 max_bytes=THUMB_MAX_BYTES):
        self._conn_factory = conn_factory or _default_thumb_conn_factory
        self._timeout = float(timeout)
        self._max_bytes = int(max_bytes)
        self._ssl_ctx = ssl.create_default_context()

    def fetch_jpeg(self, url, allowed_hosts):
        """Fetch one JPEG over HTTPS without redirects; return bytes or None."""
        try:
            parts = validate_thumb_url(url, allowed_hosts)
        except ValueError:
            return None

        req_path = parts.path or "/"
        if parts.query:
            req_path = req_path + "?" + parts.query
        host = parts.hostname
        port = parts.port or 443

        conn = None
        try:
            conn = self._conn_factory(host, port, self._timeout, self._ssl_ctx)
            headers = {
                "Host": parts.netloc,
                "User-Agent": ytdata.BROWSER_USER_AGENT,
                "Accept": "image/jpeg,image/*;q=0.5",
                "Accept-Encoding": "identity",
                "Connection": "close",
            }
            conn.request("GET", req_path, headers=headers)
            resp = conn.getresponse()
            # Never follow redirects; only accept HTTP 200.
            if resp.status != 200:
                try:
                    resp.read(1024)
                except Exception:
                    pass
                return None

            cl = resp.getheader("Content-Length")
            if cl is not None:
                cl_s = cl.strip()
                if not cl_s.isdigit() or int(cl_s) > self._max_bytes:
                    return None

            data = resp.read(self._max_bytes + 1)
            if not data or len(data) > self._max_bytes:
                return None
            # Must start like a JPEG (SOI + marker prefix FF D8 FF).
            if len(data) < 4 or not data.startswith(b"\xff\xd8\xff"):
                return None
            return bytes(data)
        except Exception:
            return None
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass


def _run_subprocess(cmd, timeout_seconds):
    """Run cmd in its own process group with a hard timeout."""
    env = dict(os.environ)
    venv_bin = os.path.dirname(layout.YTDLP_BIN)
    env["PATH"] = venv_bin + os.pathsep + env.get("PATH", "")

    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        start_new_session=True,
    )
    try:
        stdout, stderr = proc.communicate(timeout=float(timeout_seconds))
        return proc.returncode, stdout, stderr
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except OSError:
            try:
                proc.terminate()
            except OSError:
                pass
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                try:
                    proc.kill()
                except OSError:
                    pass
            try:
                proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                pass
        raise


class VideoSearchService(object):
    """Serialized, TTL-cached, rate-limited cookie-free YouTube list & thumb service."""

    def __init__(self, timeout_seconds=30, ttl_seconds=600,
                 limit=SEARCH_PAGE_SIZE,
                 channel_limit=CHANNEL_PAGE_SIZE,
                 max_search_pages=MAX_SEARCH_PAGES,
                 max_channel_pages=MAX_CHANNEL_PAGES,
                 max_requests_per_hour=MAX_REQUESTS_PER_HOUR,
                 max_duration=fetchcmd.VIDEO_MAX_DURATION,
                 runner=None, thumb_fetcher=None, clock=None, wall_clock=None,
                 on_rate_limited=None, pause_check=None):
        self.timeout_seconds = float(timeout_seconds)
        self.ttl_seconds = float(ttl_seconds)
        self.limit = int(limit)
        self.channel_limit = int(channel_limit)
        self.max_search_pages = int(max_search_pages)
        self.max_channel_pages = int(max_channel_pages)
        self.max_requests_per_hour = int(max_requests_per_hour)
        self.max_duration = max_duration
        self._runner = runner
        self._thumb_fetcher = thumb_fetcher or ThumbFetcher()
        self._clock = clock or time.monotonic
        self._wall_clock = wall_clock or time.time
        self._on_rate_limited = on_rate_limited
        self._pause_check = pause_check

        self._search_lock = threading.Lock()
        self._cache_lock = threading.Lock()
        self._cache = OrderedDict()  # (kind, key, page) -> (stored_at_mono, payload)
        self._request_times = []     # monotonic timestamps of actual yt-dlp calls

        self._thumb_lock = threading.Lock()
        self._thumb_cache = OrderedDict()   # id -> jpeg bytes (max 300)
        self._avatar_urls = OrderedDict()   # channel_id -> validated https url

    def _is_globally_paused(self):
        if self._pause_check is None:
            return None
        return self._pause_check()

    def _check_paused(self):
        until_wall = self._is_globally_paused()
        if until_wall is not None:
            raise ytdata.YtDataError(
                "paused", ytdata.format_paused_message(until_wall))

    def _consume_hourly_quota_locked(self):
        """Enforce 60 YouTube list requests/hour WITHOUT pausing G4 Music."""
        now_mono = self._clock()
        now_wall = self._wall_clock()
        cutoff = now_mono - 3600.0
        self._request_times = [t for t in self._request_times if t > cutoff]
        if len(self._request_times) >= self.max_requests_per_hour:
            wait_s = max(1.0, (self._request_times[0] + 3600.0) - now_mono)
            until_ts = now_wall + wait_s
            try:
                hhmm = time.strftime("%H:%M", time.localtime(until_ts))
                msg = (
                    "Too many video searches in the last hour; paused until %s."
                    % hhmm
                )
            except (TypeError, ValueError, OSError):
                msg = "Too many video searches in the last hour; try again later."
            raise ytdata.YtDataError("paused", msg)
        self._request_times.append(now_mono)

    def _cache_get(self, cache_key, now):
        with self._cache_lock:
            hit = self._cache.get(cache_key)
            if hit is not None and (now - hit[0]) < self.ttl_seconds:
                self._cache.move_to_end(cache_key)
                return hit[1]
        return None

    def _cache_put(self, cache_key, stored_at, value):
        with self._cache_lock:
            self._cache[cache_key] = (stored_at, value)
            self._cache.move_to_end(cache_key)
            while len(self._cache) > LIST_CACHE_MAX:
                self._cache.popitem(last=False)

    def _prior_page_ids(self, kind, target_key, page, now):
        """Collect IDs from unexpired cached earlier pages (1..page-1)."""
        prior = set()
        if page <= 1:
            return prior
        with self._cache_lock:
            for p in range(1, page):
                hit = self._cache.get((kind, target_key, p))
                if hit is None or (now - hit[0]) >= self.ttl_seconds:
                    continue
                payload = hit[1]
                items = payload.get("videos")
                if items is None:
                    items = payload.get("channels") or []
                for entry in items:
                    eid = entry.get("id")
                    if eid:
                        prior.add(eid)
        return prior

    def _run_ytdlp_json(self, cmd):
        """Run a yt-dlp list command under _search_lock and return parsed JSON."""
        self._consume_hourly_quota_locked()
        try:
            if self._runner is not None:
                rc, stdout, stderr = self._runner(cmd, self.timeout_seconds)
            else:
                rc, stdout, stderr = _run_subprocess(cmd, self.timeout_seconds)
        except subprocess.TimeoutExpired:
            raise ytdata.YtDataError(
                "offline",
                "Video search timed out. Please try again.",
            )
        except OSError:
            raise ytdata.YtDataError("internal")

        if rc != 0:
            err_code, exit_code = fetchcmd.classify_video_ytdlp_error(stderr)
            if err_code == "paused":
                if self._on_rate_limited is not None:
                    try:
                        self._on_rate_limited()
                    except Exception:
                        pass
                raise ytdata.YtDataError(
                    "paused",
                    ytdata.format_paused_message(self._wall_clock() + 3600),
                )
            msg = fetchcmd.EXIT_TO_MESSAGE.get(exit_code)
            raise ytdata.YtDataError(err_code, msg)

        try:
            raw_data = json.loads(stdout or "")
        except ValueError:
            raise ytdata.YtDataError("youtube_changed")
        return raw_data

    def _validate_page(self, page, max_pages):
        if isinstance(page, bool):
            raise ytdata.YtDataError("bad_request", "Invalid page parameter.")
        try:
            p = int(page)
        except (TypeError, ValueError):
            raise ytdata.YtDataError("bad_request", "Invalid page parameter.")
        if p < 1 or p > max_pages:
            raise ytdata.YtDataError(
                "bad_request",
                "Page must be between 1 and %d." % max_pages,
            )
        return p

    def _clone_video_page(self, payload):
        out = {
            "videos": _copy_items(payload["videos"]),
            "more": bool(payload["more"]),
            "page": int(payload["page"]),
        }
        if "id" in payload:
            out["id"] = payload["id"]
        if "title" in payload:
            out["title"] = payload["title"]
        return out

    def _clone_channel_page(self, payload):
        return {
            "channels": _copy_items(payload["channels"]),
            "more": bool(payload["more"]),
            "page": int(payload["page"]),
        }

    def remember_avatar_url(self, channel_id, url):
        """Remember a validated channel avatar URL for later /api/thumbs calls."""
        if not ids.is_channel_id(channel_id):
            return
        clean_url = _normalize_avatar_url(url)
        if not clean_url:
            return
        with self._thumb_lock:
            self._avatar_urls[channel_id] = clean_url
            self._avatar_urls.move_to_end(channel_id)
            while len(self._avatar_urls) > AVATAR_URL_CACHE_MAX:
                self._avatar_urls.popitem(last=False)

    def search(self, query):
        """Backward-compatible helper returning page 1 video list."""
        return self.search_videos(query, page=1)["videos"]

    def search_videos(self, query, page=1):
        """Search YouTube videos (page 1..5, 20 items per page)."""
        q = ids.validate_search_query(query)
        p = self._validate_page(page, self.max_search_pages)
        self._check_paused()

        target_key = q.lower()
        cache_key = ("youtube", target_key, p)
        now = self._clock()
        hit = self._cache_get(cache_key, now)
        if hit is not None:
            return self._clone_video_page(hit)

        with self._search_lock:
            self._check_paused()
            now = self._clock()
            hit = self._cache_get(cache_key, now)
            if hit is not None:
                return self._clone_video_page(hit)

            cmd = fetchcmd.yt_dlp_video_search_cmd(q, limit=self.limit, page=p)
            raw_data = self._run_ytdlp_json(cmd)
            prior_ids = self._prior_page_ids("youtube", target_key, p, self._clock())
            videos, raw_count = _extract_videos_with_raw_count(
                raw_data,
                max_duration=self.max_duration,
                exclude_ids=prior_ids,
                now=self._wall_clock(),
            )
            more = (raw_count >= self.limit) and (p < self.max_search_pages)
            payload = {
                "videos": videos,
                "more": more,
                "page": p,
            }
            self._cache_put(cache_key, self._clock(), payload)
            return self._clone_video_page(payload)

    def search_channels(self, query, page=1):
        """Search YouTube channels (page 1..5, 20 items per page)."""
        q = ids.validate_search_query(query)
        p = self._validate_page(page, self.max_search_pages)
        self._check_paused()

        target_key = q.lower()
        cache_key = ("channels", target_key, p)
        now = self._clock()
        hit = self._cache_get(cache_key, now)
        if hit is not None:
            return self._clone_channel_page(hit)

        with self._search_lock:
            self._check_paused()
            now = self._clock()
            hit = self._cache_get(cache_key, now)
            if hit is not None:
                return self._clone_channel_page(hit)

            cmd = fetchcmd.yt_dlp_channel_search_cmd(q, limit=self.limit, page=p)
            raw_data = self._run_ytdlp_json(cmd)
            prior_ids = self._prior_page_ids("channels", target_key, p, self._clock())
            channels, avatars, raw_count = extract_channel_search_results(
                raw_data, exclude_ids=prior_ids
            )
            for cid, avatar_url in avatars.items():
                self.remember_avatar_url(cid, avatar_url)

            more = (raw_count >= self.limit) and (p < self.max_search_pages)
            payload = {
                "channels": channels,
                "more": more,
                "page": p,
            }
            self._cache_put(cache_key, self._clock(), payload)
            return self._clone_channel_page(payload)

    def get_channel_videos(self, channel_id, page=1):
        """List a channel's videos newest-first (page 1..10, 30 per page)."""
        try:
            cid = ids.parse_channel_id(channel_id)
        except ids.ChannelIdError:
            raise ytdata.YtDataError("bad_request", "Invalid channel ID.")
        p = self._validate_page(page, self.max_channel_pages)
        self._check_paused()

        cache_key = ("channel", cid, p)
        now = self._clock()
        hit = self._cache_get(cache_key, now)
        if hit is not None:
            return self._clone_video_page(hit)

        with self._search_lock:
            self._check_paused()
            now = self._clock()
            hit = self._cache_get(cache_key, now)
            if hit is not None:
                return self._clone_video_page(hit)

            cmd = fetchcmd.yt_dlp_channel_videos_cmd(
                cid, limit=self.channel_limit, page=p
            )
            raw_data = self._run_ytdlp_json(cmd)
            title = _extract_channel_title(raw_data, cid)
            prior_ids = self._prior_page_ids("channel", cid, p, self._clock())
            videos, raw_count = _extract_videos_with_raw_count(
                raw_data,
                max_duration=self.max_duration,
                default_channel=title,
                default_channel_id=cid,
                exclude_ids=prior_ids,
                now=self._wall_clock(),
            )
            more = (raw_count >= self.channel_limit) and (p < self.max_channel_pages)
            payload = {
                "id": cid,
                "title": title,
                "videos": videos,
                "more": more,
                "page": p,
            }
            self._cache_put(cache_key, self._clock(), payload)
            return self._clone_video_page(payload)

    def fetch_thumbs(self, id_list):
        """Fetch JPEG thumbnails for up to 30 video/channel IDs.

        Returns {id: jpeg_bytes}. Missing or failing pictures are omitted,
        never an error. Returns {} with zero network requests while paused.
        """
        if self._is_globally_paused() is not None:
            return {}

        results = {}
        to_fetch = []  # (item_id, url, allowed_hosts)

        with self._thumb_lock:
            for item_id in id_list:
                cached = self._thumb_cache.get(item_id)
                if cached is not None:
                    self._thumb_cache.move_to_end(item_id)
                    results[item_id] = cached
                    continue
                if ids.is_video_id(item_id):
                    to_fetch.append((
                        item_id,
                        video_thumb_url(item_id),
                        (VIDEO_THUMB_HOST,),
                    ))
                elif ids.is_channel_id(item_id):
                    avatar_url = self._avatar_urls.get(item_id)
                    if avatar_url:
                        to_fetch.append((
                            item_id,
                            avatar_url,
                            ALLOWED_CHANNEL_AVATAR_HOSTS,
                        ))

        if not to_fetch:
            return results

        def _fetch_one(job):
            item_id, url, allowed_hosts = job
            data = self._thumb_fetcher.fetch_jpeg(url, allowed_hosts)
            return item_id, data

        workers = min(THUMB_MAX_CONCURRENT, len(to_fetch))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            fetched = list(pool.map(_fetch_one, to_fetch))

        with self._thumb_lock:
            for item_id, data in fetched:
                if data is not None:
                    self._thumb_cache[item_id] = data
                    self._thumb_cache.move_to_end(item_id)
                    while len(self._thumb_cache) > THUMB_CACHE_MAX:
                        self._thumb_cache.popitem(last=False)
                    results[item_id] = data
        return results

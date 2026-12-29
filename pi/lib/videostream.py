# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Live YouTube video streaming over FLV for G4 Video.

Standard library only.  Streams 240p/360p DASH video+audio directly into FLV:
- POST /api/stream: prepares one video (default quality 240: 133+140, else
  160+140; quality 360: 134+140, else 133+140, else 160+140) without cookies.
  Tries visionos first; probes first 256 KB + last byte of video and audio in
  parallel; on HTTP 403 or missing formats falls back once to normal clients
  while holding work/fetch.lock (wait at most 60 s).
- Caches extracted metadata and parsed sidx indices in memory for 5 hours for
  the last 5 videos so jumps reuse addresses and do not count against limits.
- GET /stream/<token>.flv: two feeder threads fetch bounded pieces (256 KB
  first, doubling up to 2 MB, 3 tries per request) into OS pipes for ffmpeg,
  which muxes FLV with -copyts, audio bitstream trim at K, and
  -output_ts_offset -K.
- Never more than one stream or preparation at a time; cleans up process groups
  and threads on disconnect, new choice, 20-minute write stall, or server stop.
- Strict security: only https://*.googlevideo.com (also after redirects), no
  open-ended Range headers, no cookies, no YouTube URLs in responses, logs,
  errors, or process arguments.
"""

from collections import OrderedDict
import errno
import fcntl
import http.client
import json
import math
import os
import re
import secrets
import signal
import ssl
import struct
import subprocess
import threading
import time
from urllib.parse import urljoin, urlsplit

import fetchcmd
import ids
import layout
import ytdata

VALID_QUALITIES = ("240", "360")
DEFAULT_QUALITY = "240"

INIT_PROBE_BYTES = 256 * 1024
MAX_RANGE_BYTES = 2 * 1024 * 1024
PIPE_WRITE_SLICE = 64 * 1024
MAX_REDIRECTS = 5
FETCH_RETRIES = 3

META_CACHE_TTL_SECONDS = 5 * 3600
META_CACHE_MAX_VIDEOS = 5
NORMAL_EXTRACT_ATTEMPTS = 4
DEFAULT_LOCK_WAIT_SECONDS = 60.0
DEFAULT_EXTRACT_TIMEOUT_SECONDS = 90.0
DEFAULT_HTTP_TIMEOUT_SECONDS = 20.0
DEFAULT_STREAM_WRITE_TIMEOUT_SECONDS = 20 * 60

_AUDIO_140_RE = re.compile(r"\A140(?:-[A-Za-z0-9_.-]+)?\Z")
_CONTENT_RANGE_RE = re.compile(r"\Abytes\s+(\d+)-(\d+)/(\d+|\*)\Z", re.I)
_TOKEN_PATH_RE = re.compile(r"\A/stream/([0-9a-f]{32})\.flv\Z")

_DEFAULT_DIMS = {
    "134": (640, 360),
    "133": (426, 240),
    "160": (256, 144),
}


class StreamUrlError(ValueError):
    """Raised when a URL fails the https://*.googlevideo.com check."""


class HttpForbiddenError(Exception):
    """Raised when YouTube returns HTTP 403 on a media range request."""


class HttpRateLimitError(Exception):
    """Raised when YouTube returns HTTP 429 on a media range request."""


class HttpFetchError(Exception):
    """Raised for other HTTP/network errors without exposing any URL."""


class CancelledError(Exception):
    """Raised when a preparation or fetch is superseded or shut down."""


def validate_googlevideo_url(url):
    """Verify url is https on a host strictly ending in .googlevideo.com."""
    if not isinstance(url, str) or not url or len(url) > 8192:
        raise StreamUrlError("invalid stream URL")
    if any(ord(ch) <= 0x20 or ord(ch) == 0x7F for ch in url):
        raise StreamUrlError("stream URL contains control characters")
    try:
        parts = urlsplit(url)
    except ValueError:
        raise StreamUrlError("malformed stream URL")
    if parts.scheme.lower() != "https":
        raise StreamUrlError("stream URL must use https")
    if parts.username or parts.password:
        raise StreamUrlError("stream URL must not contain credentials")
    try:
        port = parts.port
    except ValueError:
        raise StreamUrlError("invalid port in stream URL")
    if port is not None and port != 443:
        raise StreamUrlError("non-standard port in stream URL")
    host = (parts.hostname or "").lower().rstrip(".")
    if (not host
            or not host.endswith(".googlevideo.com")
            or len(host) <= len(".googlevideo.com")):
        raise StreamUrlError("stream host is not under .googlevideo.com")
    # Ensure hostname labels are safe ASCII characters.
    for label in host.split("."):
        if not label or not re.match(r"\A[a-z0-9-]+\Z", label):
            raise StreamUrlError("invalid hostname in stream URL")
    return parts


def parse_stream_token(path):
    """Extract the 32-hex-char token from /stream/<token>.flv, or None."""
    m = _TOKEN_PATH_RE.match(path or "")
    return m.group(1) if m else None


def parse_start_seconds(raw, max_duration=fetchcmd.VIDEO_MAX_DURATION):
    """Validate and parse POST /api/stream start parameter."""
    if raw is None or raw == "":
        return 0.0
    if isinstance(raw, bool):
        raise ytdata.YtDataError("bad_request", "Invalid start time.")
    try:
        val = float(str(raw).strip())
    except ValueError:
        raise ytdata.YtDataError("bad_request", "Invalid start time.")
    if not math.isfinite(val) or val < 0.0 or val > float(max_duration):
        raise ytdata.YtDataError("bad_request", "Invalid start time.")
    return val


def parse_quality(raw):
    """Validate and parse POST /api/stream quality parameter (default 240)."""
    if raw is None or raw == "":
        return DEFAULT_QUALITY
    q = str(raw).strip()
    if q not in VALID_QUALITIES:
        raise ytdata.YtDataError(
            "bad_request", "Invalid quality (expected 240 or 360).")
    return q


# --- MP4 box & sidx parsing --------------------------------------------------

class SidxSegment(object):
    __slots__ = ("index", "offset", "size", "start_pts", "duration_pts",
                 "timescale")

    def __init__(self, index, offset, size, start_pts, duration_pts, timescale):
        self.index = int(index)
        self.offset = int(offset)
        self.size = int(size)
        self.start_pts = int(start_pts)
        self.duration_pts = int(duration_pts)
        self.timescale = int(timescale)

    @property
    def start_time(self):
        return self.start_pts / float(self.timescale)

    @property
    def duration(self):
        return self.duration_pts / float(self.timescale)

    @property
    def end_time(self):
        return (self.start_pts + self.duration_pts) / float(self.timescale)


class ParsedMp4Index(object):
    __slots__ = ("init_bytes", "segments", "sidx_end")

    def __init__(self, init_bytes, segments, sidx_end):
        self.init_bytes = init_bytes
        self.segments = segments
        self.sidx_end = int(sidx_end)


class IncompleteIndexError(Exception):
    """Raised when the sidx or moov box extends past the probed byte prefix."""

    def __init__(self, needed_end):
        super(IncompleteIndexError, self).__init__("incomplete index")
        self.needed_end = int(needed_end)


def parse_mp4_sidx(buf):
    """Parse top-level init boxes (ftyp/moov) and sidx index from MP4 prefix.

    Returns ParsedMp4Index.  Raises IncompleteIndexError(needed_end) if an
    init or sidx box is truncated at the end of `buf`, or
    YtDataError("youtube_changed") if the file has no valid sidx/moov.
    """
    n = len(buf)
    pos = 0
    init_parts = []
    has_ftyp = False
    has_moov = False
    sidx_data = None
    sidx_end = None

    while pos + 8 <= n:
        size, btype_raw = struct.unpack(">I4s", buf[pos:pos + 8])
        header_len = 8
        if size == 1:
            if pos + 16 > n:
                raise IncompleteIndexError(pos + 16)
            size = struct.unpack(">Q", buf[pos + 8:pos + 16])[0]
            header_len = 16
        elif size == 0:
            break
        if size < header_len:
            raise ytdata.YtDataError("youtube_changed")

        btype = btype_raw.decode("latin-1")
        box_end = pos + size

        if btype == "moof" or btype == "mdat":
            # Reached media segments; stop scanning.
            break

        if box_end > n:
            # Need more header bytes to complete moov or sidx.
            if box_end > 8 * 1024 * 1024:
                raise ytdata.YtDataError("youtube_changed")
            raise IncompleteIndexError(box_end)

        if btype == "sidx":
            if sidx_data is None:
                sidx_data = buf[pos + header_len:box_end]
                sidx_end = box_end
        else:
            if btype == "ftyp":
                has_ftyp = True
            elif btype == "moov":
                has_moov = True
            init_parts.append(buf[pos:box_end])

        pos = box_end
        if has_ftyp and has_moov and sidx_data is not None:
            break

    if not has_ftyp or not has_moov or sidx_data is None or sidx_end is None:
        raise ytdata.YtDataError("youtube_changed")

    segments = _decode_sidx_payload(sidx_data, sidx_end)
    if not segments:
        raise ytdata.YtDataError("youtube_changed")
    return ParsedMp4Index(b"".join(init_parts), segments, sidx_end)


def _decode_sidx_payload(payload, sidx_end):
    if len(payload) < 12:
        raise ytdata.YtDataError("youtube_changed")
    version = payload[0]
    _ref_id, timescale = struct.unpack(">II", payload[4:12])
    if timescale <= 0:
        raise ytdata.YtDataError("youtube_changed")
    off = 12
    if version == 0:
        if len(payload) < off + 8:
            raise ytdata.YtDataError("youtube_changed")
        earliest_pts, first_offset = struct.unpack(">II", payload[off:off + 8])
        off += 8
    elif version == 1:
        if len(payload) < off + 16:
            raise ytdata.YtDataError("youtube_changed")
        earliest_pts, first_offset = struct.unpack(">QQ", payload[off:off + 16])
        off += 16
    else:
        raise ytdata.YtDataError("youtube_changed")

    if len(payload) < off + 4:
        raise ytdata.YtDataError("youtube_changed")
    _reserved, ref_count = struct.unpack(">HH", payload[off:off + 4])
    off += 4
    if ref_count <= 0 or len(payload) < off + ref_count * 12:
        raise ytdata.YtDataError("youtube_changed")

    cur_offset = sidx_end + first_offset
    cur_pts = earliest_pts
    segments = []
    for i in range(ref_count):
        w0, sub_dur, _w2 = struct.unpack(">III", payload[off:off + 12])
        off += 12
        ref_type = (w0 >> 31) & 1
        ref_size = w0 & 0x7FFFFFFF
        if ref_type != 0 or ref_size <= 0:
            raise ytdata.YtDataError("youtube_changed")
        segments.append(SidxSegment(
            index=i,
            offset=cur_offset,
            size=ref_size,
            start_pts=cur_pts,
            duration_pts=sub_dur,
            timescale=timescale,
        ))
        cur_offset += ref_size
        cur_pts += sub_dur
    return segments


def pick_video_segment(segments, start_seconds):
    """Pick the last video segment whose start_time <= start_seconds."""
    chosen = segments[0]
    target = float(start_seconds) + 1e-6
    for seg in segments:
        if seg.start_time <= target:
            chosen = seg
        else:
            break
    return chosen


def pick_audio_segment(segments, k_seconds):
    """Pick the audio segment containing K (last with start_time <= K)."""
    chosen = segments[0]
    target = float(k_seconds) + 1e-6
    for seg in segments:
        if seg.start_time <= target:
            chosen = seg
        else:
            break
    return chosen


# --- HTTP range fetcher (bounded <= 2 MB, strict host + redirect check) ------

def _default_conn_factory(host, port, timeout, ssl_ctx):
    return http.client.HTTPSConnection(
        host, port=port or 443, timeout=timeout, context=ssl_ctx)


class RangeFetcher(object):
    """Bounded HTTP range client enforcing https://*.googlevideo.com."""

    def __init__(self, conn_factory=None, timeout=DEFAULT_HTTP_TIMEOUT_SECONDS):
        self._conn_factory = conn_factory or _default_conn_factory
        self._timeout = float(timeout)
        self._ssl_ctx = ssl.create_default_context()

    def fetch_range(self, url, start, end, cancel_event=None):
        """Fetch inclusive byte range [start, end] (at most MAX_RANGE_BYTES).

        Returns (data_bytes, total_size_or_None).
        Never sends an open-ended Range header.  Validates every URL and
        every redirect target against https://*.googlevideo.com.
        """
        start = int(start)
        end = int(end)
        if start < 0 or end < start:
            raise ValueError("invalid byte range")
        length = end - start + 1
        if length > MAX_RANGE_BYTES:
            raise ValueError("byte range exceeds 2 MB limit")

        current_url = url
        for _redir in range(MAX_REDIRECTS + 1):
            if cancel_event is not None and cancel_event.is_set():
                raise CancelledError()
            parts = validate_googlevideo_url(current_url)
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
                    "Accept": "*/*",
                    "Accept-Encoding": "identity",
                    "Connection": "close",
                    "Range": "bytes=%d-%d" % (start, end),
                }
                conn.request("GET", req_path, headers=headers)
                resp = conn.getresponse()
                status = resp.status

                if status in (301, 302, 303, 307, 308):
                    loc = resp.getheader("Location")
                    resp.read(4096)
                    if not loc:
                        raise HttpFetchError("redirect without Location")
                    current_url = urljoin(current_url, loc)
                    # Validate redirect target immediately before looping.
                    validate_googlevideo_url(current_url)
                    continue

                if status == 403:
                    resp.read(1024)
                    raise HttpForbiddenError("forbidden")
                if status == 429:
                    resp.read(1024)
                    raise HttpRateLimitError("rate_limited")
                if status not in (200, 206):
                    resp.read(1024)
                    raise HttpFetchError("http status %d" % status)

                total_size = None
                cr = resp.getheader("Content-Range")
                if cr:
                    m = _CONTENT_RANGE_RE.match(cr.strip())
                    if m and m.group(3) != "*":
                        total_size = int(m.group(3))

                if status == 200:
                    if start != 0:
                        raise HttpFetchError("server ignored Range header")
                    cl = resp.getheader("Content-Length")
                    if cl and cl.strip().isdigit():
                        total_size = int(cl.strip())

                # Read in slices so cancel_event interrupts promptly and cap size.
                chunks = []
                got = 0
                limit = length
                while got < limit:
                    if cancel_event is not None and cancel_event.is_set():
                        raise CancelledError()
                    chunk = resp.read(min(65536, limit - got))
                    if not chunk:
                        break
                    chunks.append(chunk)
                    got += len(chunk)
                data = b"".join(chunks)
                if status == 200 and total_size is None:
                    total_size = len(data)
                return data, total_size
            except (StreamUrlError, HttpForbiddenError, HttpRateLimitError,
                    HttpFetchError, CancelledError):
                raise
            except Exception as exc:
                raise HttpFetchError("network error: %s" % exc.__class__.__name__)
            finally:
                if conn is not None:
                    try:
                        conn.close()
                    except Exception:
                        pass

        raise HttpFetchError("too many redirects")


# --- format selection --------------------------------------------------------

def _audio_sort_key(fmt):
    fid = str(fmt.get("format_id") or "")
    exact = 0 if fid == "140" else 1
    is_drc = 1 if "drc" in fid.lower() else 0
    lang_pref = fmt.get("language_preference")
    if not isinstance(lang_pref, (int, float)) or isinstance(lang_pref, bool):
        lang_pref = 0
    note = str(fmt.get("format_note") or "").lower()
    is_orig = 0 if "original" in note or "default" in note else 1
    return (exact, -int(lang_pref), is_orig, is_drc, fid)


def select_formats(raw_data, quality=DEFAULT_QUALITY):
    """Select (video_fmt_dict, audio_fmt_dict) from yt-dlp -J JSON.

    Each returned dict contains only safe fields: format_id, url, width,
    height, filesize.  Raises YtDataError("youtube_changed") if missing or
    if any URL fails validate_googlevideo_url.
    """
    if not isinstance(raw_data, dict):
        raise ytdata.YtDataError("youtube_changed")
    formats = raw_data.get("formats")
    if not isinstance(formats, list):
        raise ytdata.YtDataError("youtube_changed")

    by_id = {}
    audio_cands = []
    for fmt in formats:
        if not isinstance(fmt, dict):
            continue
        fid = str(fmt.get("format_id") or "")
        url = fmt.get("url")
        if not fid or not isinstance(url, str) or not url:
            continue
        if fid in ("134", "133", "160"):
            by_id.setdefault(fid, fmt)
        elif _AUDIO_140_RE.match(fid):
            audio_cands.append(fmt)

    # Some videos have no 240p at all: take 360p and let the Pi scale it to
    # 240p (see build_ffmpeg_stream_cmd) rather than show 144p.
    v_order = (("134", "133", "160") if quality == "360"
               else ("133", "134", "160"))
    v_raw = None
    for cand in v_order:
        if cand in by_id:
            v_raw = by_id[cand]
            break

    audio_cands.sort(key=_audio_sort_key)
    a_raw = audio_cands[0] if audio_cands else None

    if v_raw is None or a_raw is None:
        raise ytdata.YtDataError("youtube_changed")

    try:
        validate_googlevideo_url(v_raw["url"])
        validate_googlevideo_url(a_raw["url"])
    except StreamUrlError:
        raise ytdata.YtDataError("youtube_changed")

    v_id = str(v_raw["format_id"])
    a_id = str(a_raw["format_id"])
    def_w, def_h = _DEFAULT_DIMS.get(v_id, (426, 240))
    w = v_raw.get("width")
    h = v_raw.get("height")
    width = int(w) if isinstance(w, int) and w > 0 else def_w
    height = int(h) if isinstance(h, int) and h > 0 else def_h

    v_fs = v_raw.get("filesize") or v_raw.get("filesize_approx")
    a_fs = a_raw.get("filesize") or a_raw.get("filesize_approx")

    if v_id == "134" and quality != "360" and height > 240:
        width = int(round(width * 240.0 / height / 2.0)) * 2
        height = 240

    return (
        {
            "format_id": v_id,
            "url": v_raw["url"],
            "width": width,
            "height": height,
            "filesize": int(v_fs) if isinstance(v_fs, int) and v_fs > 0 else None,
        },
        {
            "format_id": a_id,
            "url": a_raw["url"],
            "filesize": int(a_fs) if isinstance(a_fs, int) and a_fs > 0 else None,
        },
    )


def build_ffmpeg_stream_cmd(v_fd, a_fd, k_seconds, ffmpeg_bin="ffmpeg",
                            scale=None):
    """Build the ffmpeg pipe-muxing argv list (never contains any URL)."""
    k_val = max(0.0, float(k_seconds))
    k_str = "%.6f" % k_val
    neg_k_str = "%.6f" % (-k_val if k_val > 0.0 else 0.0)
    if scale is None:
        video = ["-c", "copy"]
    else:
        # fastdecode: no CABAC or deblocking, which is kinder to the G4.
        video = ["-vf", "scale=%d:%d" % (int(scale[0]), int(scale[1])),
                 "-c:v", "libx264", "-preset", "veryfast",
                 "-tune", "fastdecode", "-profile:v", "main",
                 "-b:v", "300k", "-maxrate", "450k", "-bufsize", "900k",
                 "-pix_fmt", "yuv420p", "-fps_mode", "passthrough",
                 "-c:a", "copy"]
    return [
        ffmpeg_bin,
        "-nostdin",
        "-v", "warning",
        "-copyts",
        "-f", "mp4", "-i", "pipe:%d" % int(v_fd),
        "-f", "mp4", "-i", "pipe:%d" % int(a_fd),
        "-map", "0:v:0",
        "-map", "1:a:0",
    ] + video + [
        "-bsf:a", "noise=drop=lt(pts*tb\\,%s)" % k_str,
        "-output_ts_offset", neg_k_str,
        "-flvflags", "no_duration_filesize",
        "-flush_packets", "1",
        "-f", "flv",
        "pipe:1",
    ]


# --- process group cleanup helper --------------------------------------------

def _kill_proc_group(proc, wait_sigterm=2.0):
    if proc is None:
        return
    if proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except OSError:
            try:
                proc.terminate()
            except OSError:
                pass
        try:
            proc.wait(timeout=wait_sigterm)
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
    else:
        try:
            proc.wait(timeout=0.5)
        except subprocess.TimeoutExpired:
            pass


# --- active ffmpeg stream ----------------------------------------------------

class _PreparedStream(object):
    """Everything needed to start GET /stream/<token>.flv."""

    def __init__(self, token, video_id, title, duration, width, height, itag,
                 k_seconds, v_url, v_index, v_start_idx, v_probe_buf, v_total,
                 a_url, a_index, a_start_idx, a_probe_buf, a_total):
        self.token = token
        self.video_id = video_id
        self.title = title
        self.duration = duration
        self.width = width
        self.height = height
        self.itag = itag
        self.k_seconds = k_seconds
        self.v_url = v_url
        self.v_index = v_index
        self.v_start_idx = v_start_idx
        self.v_probe_buf = v_probe_buf
        self.v_total = v_total
        self.a_url = a_url
        self.a_index = a_index
        self.a_start_idx = a_start_idx
        self.a_probe_buf = a_probe_buf
        self.a_total = a_total


def _write_all_fd(fd, data, cancel_event):
    """Write all bytes in `data` to `fd` in slices, respecting cancel_event."""
    view = memoryview(data)
    written = 0
    total = len(data)
    while written < total:
        if cancel_event.is_set():
            return False
        end = min(total, written + PIPE_WRITE_SLICE)
        try:
            n = os.write(fd, view[written:end])
        except OSError:
            return False
        if n <= 0:
            return False
        written += n
    return True


class ActiveStream(object):
    """Owns one ffmpeg process and its two range-fetching feeder threads."""

    def __init__(self, prepared, fetcher, ffmpeg_bin="ffmpeg", on_log=None,
                 on_rate_limited=None, on_cache_invalidate=None):
        self.prepared = prepared
        self._fetcher = fetcher
        self._ffmpeg_bin = ffmpeg_bin
        self._on_log = on_log
        self._on_rate_limited = on_rate_limited
        self._on_cache_invalidate = on_cache_invalidate
        self._cancel = threading.Event()
        self._lock = threading.Lock()
        self._proc = None
        self._threads = []
        self._stopped = False

    def _log(self, msg):
        if self._on_log is not None:
            self._on_log(ids.redact_urls(msg))

    def _invalidate_cache(self):
        if self._on_cache_invalidate is not None:
            try:
                self._on_cache_invalidate()
            except Exception:
                pass

    def start(self):
        v_r, v_w = os.pipe()
        a_r, a_w = os.pipe()
        try:
            scale = None
            if (self.prepared.itag.startswith("134+")
                    and self.prepared.height == 240):
                scale = (self.prepared.width, self.prepared.height)
            cmd = build_ffmpeg_stream_cmd(
                v_r, a_r, self.prepared.k_seconds, ffmpeg_bin=self._ffmpeg_bin,
                scale=scale)
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                pass_fds=(v_r, a_r),
                start_new_session=True,
            )
        except BaseException:
            for fd in (v_r, v_w, a_r, a_w):
                try:
                    os.close(fd)
                except OSError:
                    pass
            raise

        # Close read ends in the parent immediately so broken pipes surface.
        for fd in (v_r, a_r):
            try:
                os.close(fd)
            except OSError:
                pass

        with self._lock:
            self._proc = proc

        t_v = threading.Thread(
            target=self._feed_track,
            args=(
                "video", v_w, self.prepared.v_url, self.prepared.v_index,
                self.prepared.v_start_idx, self.prepared.v_probe_buf,
            ),
            name="g4-stream-v",
            daemon=True,
        )
        t_a = threading.Thread(
            target=self._feed_track,
            args=(
                "audio", a_w, self.prepared.a_url, self.prepared.a_index,
                self.prepared.a_start_idx, self.prepared.a_probe_buf,
            ),
            name="g4-stream-a",
            daemon=True,
        )
        t_err = threading.Thread(
            target=self._drain_stderr,
            args=(proc.stderr,),
            name="g4-stream-err",
            daemon=True,
        )
        self._threads = [t_v, t_a, t_err]
        t_v.start()
        t_a.start()
        t_err.start()
        return proc.stdout

    def _drain_stderr(self, pipe):
        try:
            while True:
                data = pipe.read(4096)
                if not data:
                    break
        except Exception:
            pass
        finally:
            try:
                pipe.close()
            except Exception:
                pass

    def _feed_track(self, label, write_fd, url, mp4_idx, start_seg_idx,
                    probe_buf):
        try:
            if not _write_all_fd(write_fd, mp4_idx.init_bytes, self._cancel):
                return

            segs = mp4_idx.segments[start_seg_idx:]
            if not segs:
                return

            # Group contiguous segments into runs (normally all 1 run).
            runs = []
            run_start = segs[0].offset
            run_end = segs[0].offset + segs[0].size
            for seg in segs[1:]:
                if seg.offset == run_end:
                    run_end = seg.offset + seg.size
                else:
                    runs.append((run_start, run_end))
                    run_start = seg.offset
                    run_end = seg.offset + seg.size
            runs.append((run_start, run_end))

            chunk_size = INIT_PROBE_BYTES  # 256 KB first, doubling up to 2 MB
            probe_len = len(probe_buf) if probe_buf else 0

            for r_start, r_end in runs:
                pos = r_start
                while pos < r_end and not self._cancel.is_set():
                    # Reuse bytes already read during the initial 256 KB probe.
                    if probe_buf and pos < probe_len:
                        take_end = min(r_end, probe_len)
                        if not _write_all_fd(
                                write_fd, probe_buf[pos:take_end], self._cancel):
                            return
                        pos = take_end
                        continue

                    req_end = min(r_end - 1, pos + chunk_size - 1)
                    data = self._fetch_with_retries(label, url, pos, req_end)
                    if data is None:
                        return
                    if not data:
                        self._log("stream %s feeder gave up id=%s reason=empty_chunk"
                                  % (label, self.prepared.video_id))
                        self._invalidate_cache()
                        return
                    if not _write_all_fd(write_fd, data, self._cancel):
                        return
                    pos += len(data)
                    if chunk_size < MAX_RANGE_BYTES:
                        chunk_size = min(MAX_RANGE_BYTES, chunk_size * 2)
        except CancelledError:
            pass
        except Exception as exc:
            self._log("stream %s feeder gave up id=%s reason=%s"
                      % (label, self.prepared.video_id, exc.__class__.__name__))
            self._invalidate_cache()
        finally:
            try:
                os.close(write_fd)
            except OSError:
                pass

    def _fetch_with_retries(self, label, url, start, end):
        for attempt in range(FETCH_RETRIES):
            if self._cancel.is_set():
                return None
            try:
                data, _total = self._fetcher.fetch_range(
                    url, start, end, cancel_event=self._cancel)
                return data
            except CancelledError:
                return None
            except HttpRateLimitError:
                self._log("stream %s feeder gave up id=%s reason=rate_limited"
                          % (label, self.prepared.video_id))
                self._invalidate_cache()
                if self._on_rate_limited is not None:
                    try:
                        self._on_rate_limited()
                    except Exception:
                        pass
                return None
            except HttpForbiddenError:
                self._log("stream %s feeder gave up id=%s reason=http_403"
                          % (label, self.prepared.video_id))
                self._invalidate_cache()
                return None
            except StreamUrlError:
                self._log("stream %s feeder gave up id=%s reason=invalid_url"
                          % (label, self.prepared.video_id))
                self._invalidate_cache()
                return None
            except HttpFetchError as exc:
                if attempt + 1 >= FETCH_RETRIES:
                    self._log("stream %s feeder gave up id=%s reason=%s"
                              % (label, self.prepared.video_id, str(exc)))
                    self._invalidate_cache()
                    return None
                if self._cancel.wait(timeout=0.3 * (attempt + 1)):
                    return None
        return None

    def stop(self):
        with self._lock:
            if self._stopped:
                return
            self._stopped = True
            self._cancel.set()
            proc = self._proc
        if proc is not None:
            _kill_proc_group(proc, wait_sigterm=1.5)
        for t in self._threads:
            t.join(timeout=1.0)


# --- VideoStreamService ------------------------------------------------------

class _CachedVideo(object):
    def __init__(self, video_id, title, duration, raw_data, fetched_at_mono,
                 used_normal_clients):
        self.video_id = video_id
        self.title = title
        self.duration = duration
        self.raw_data = raw_data
        self.fetched_at_mono = fetched_at_mono
        self.used_normal_clients = used_normal_clients
        # (v_itag, a_itag) -> dict with v_url, a_url, v_index, a_index, ...
        self.probed = {}


class VideoStreamService(object):
    """Prepares and serves live YouTube FLV streams (one at a time)."""

    def __init__(self, config=None, state_path=None, lock_path=None,
                 ffmpeg_bin="ffmpeg", fetcher=None, ytdlp_runner=None,
                 clock=None, wall_clock=None, on_log=None,
                 on_rate_limited=None, pause_check=None,
                 lock_wait_seconds=DEFAULT_LOCK_WAIT_SECONDS,
                 extract_timeout_seconds=DEFAULT_EXTRACT_TIMEOUT_SECONDS,
                 write_timeout_seconds=DEFAULT_STREAM_WRITE_TIMEOUT_SECONDS):
        self.config = config
        self.state_path = state_path
        self.lock_path = lock_path or os.path.join(layout.WORK_DIR, "fetch.lock")
        self.ffmpeg_bin = ffmpeg_bin
        self._fetcher = fetcher or RangeFetcher()
        self._ytdlp_runner = ytdlp_runner
        self._clock = clock or time.monotonic
        self._wall_clock = wall_clock or time.time
        self._on_log = on_log
        self._on_rate_limited = on_rate_limited
        self._pause_check = pause_check
        self.lock_wait_seconds = float(lock_wait_seconds)
        self.extract_timeout_seconds = float(extract_timeout_seconds)
        self.write_timeout_seconds = float(write_timeout_seconds)

        self._max_per_hour = (
            int(getattr(config, "video_max_prepares_per_hour", 20))
            if config is not None else 20
        )
        self._max_per_day = (
            int(getattr(config, "video_max_prepares_per_day", 100))
            if config is not None else 100
        )
        self._max_duration = (
            int(getattr(config, "video_max_duration_seconds",
                        fetchcmd.VIDEO_MAX_DURATION))
            if config is not None else fetchcmd.VIDEO_MAX_DURATION
        )
        self._pause_seconds = (
            float(getattr(config, "pause_seconds", 3600))
            if config is not None else 3600.0
        )

        self._lock = threading.RLock()
        self._gen = 0
        self._prep_cancel = threading.Event()
        self._prep_proc = None
        self._prepared = None         # active _PreparedStream waiting/serving
        self._active_stream = None    # currently running ActiveStream
        self._meta_cache = OrderedDict()  # video_id -> _CachedVideo

        self._prepare_times = []
        self._paused_until_mono = 0.0
        self._paused_until_wall = 0.0
        self._load_state()

    def _log(self, msg):
        if self._on_log is not None:
            self._on_log(ids.redact_urls(msg))

    # --- persistent limits & pause state -------------------------------------

    def _load_state(self):
        if not self.state_path or not os.path.isfile(self.state_path):
            return
        try:
            with open(self.state_path, "r", encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            return
        if not isinstance(data, dict):
            return
        now_mono = self._clock()
        now_wall = self._wall_clock()
        raw_times = data.get("prepare_times")
        if isinstance(raw_times, list):
            restored = []
            for ts in raw_times:
                if isinstance(ts, (int, float)) and not isinstance(ts, bool):
                    age = now_wall - float(ts)
                    if 0.0 <= age < 86400.0:
                        restored.append(now_mono - age)
            restored.sort()
            self._prepare_times = restored
        paused_wall = data.get("paused_until")
        if (isinstance(paused_wall, (int, float))
                and not isinstance(paused_wall, bool)
                and float(paused_wall) > now_wall):
            rem = float(paused_wall) - now_wall
            self._paused_until_wall = float(paused_wall)
            self._paused_until_mono = now_mono + rem

    def _save_state_locked(self, now_mono, now_wall):
        if not self.state_path:
            return
        wall_times = []
        for t in self._prepare_times:
            age = now_mono - t
            if 0.0 <= age < 86400.0:
                wall_times.append(round(now_wall - age, 3))
        payload = {
            "prepare_times": wall_times,
            "paused_until": (
                round(self._paused_until_wall, 3)
                if self._paused_until_mono > now_mono else 0.0
            ),
        }
        tmp = "%s.tmp.%d" % (self.state_path, os.getpid())
        try:
            parent = os.path.dirname(self.state_path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            flags = (os.O_WRONLY | os.O_CREAT | os.O_TRUNC
                     | getattr(os, "O_NOFOLLOW", 0))
            fd = os.open(tmp, flags, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(payload, f, sort_keys=True)
                f.write("\n")
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.state_path)
        except OSError:
            try:
                os.unlink(tmp)
            except OSError:
                pass

    def paused_until_wall(self):
        now_mono = self._clock()
        with self._lock:
            if self._paused_until_mono > now_mono:
                return self._paused_until_wall
            return None

    def trigger_pause(self):
        now_mono = self._clock()
        now_wall = self._wall_clock()
        with self._lock:
            self._paused_until_mono = max(
                self._paused_until_mono, now_mono + self._pause_seconds)
            self._paused_until_wall = max(
                self._paused_until_wall, now_wall + self._pause_seconds)
            self._save_state_locked(now_mono, now_wall)
        self.cancel_all()

    def _notify_rate_limited(self):
        self.trigger_pause()
        if self._on_rate_limited is not None:
            try:
                self._on_rate_limited()
            except Exception:
                pass

    def _check_paused(self):
        until = self.paused_until_wall()
        if until is None and self._pause_check is not None:
            until = self._pause_check()
        if until is not None:
            raise ytdata.YtDataError(
                "paused", ytdata.format_paused_message(until))

    def _consume_prepare_quota(self):
        now_mono = self._clock()
        now_wall = self._wall_clock()
        with self._lock:
            if self._paused_until_mono > now_mono:
                raise ytdata.YtDataError(
                    "paused",
                    ytdata.format_paused_message(self._paused_until_wall),
                )
            day_cutoff = now_mono - 86400.0
            self._prepare_times = [
                t for t in self._prepare_times if t > day_cutoff]
            hour_cutoff = now_mono - 3600.0
            hour_times = [t for t in self._prepare_times if t > hour_cutoff]
            if len(hour_times) >= self._max_per_hour:
                wait_s = max(1.0, (hour_times[0] + 3600.0) - now_mono)
                raise ytdata.YtDataError(
                    "paused", ytdata.format_paused_message(now_wall + wait_s))
            if len(self._prepare_times) >= self._max_per_day:
                wait_s = max(1.0, (self._prepare_times[0] + 86400.0) - now_mono)
                raise ytdata.YtDataError(
                    "paused", ytdata.format_paused_message(now_wall + wait_s))
            self._prepare_times.append(now_mono)
            self._save_state_locked(now_mono, now_wall)

    # --- lifecycle & cancellation --------------------------------------------

    def _begin_new_generation(self):
        """Cancel any active preparation and stream; return (gen, cancel_event)."""
        with self._lock:
            self._gen += 1
            my_gen = self._gen
            old_cancel = self._prep_cancel
            old_proc = self._prep_proc
            old_stream = self._active_stream
            self._prep_cancel = threading.Event()
            my_cancel = self._prep_cancel
            self._prep_proc = None
            self._prepared = None
            self._active_stream = None
        old_cancel.set()
        if old_proc is not None:
            _kill_proc_group(old_proc, wait_sigterm=1.0)
        if old_stream is not None:
            old_stream.stop()
        return my_gen, my_cancel

    def cancel_all(self):
        """End any running preparation and stream."""
        self._begin_new_generation()

    def stop(self):
        """Shut down cleanly when g4-server stops."""
        self.cancel_all()

    # --- yt-dlp extraction (no cookies, visionos first, normal under lock) ---

    def _run_ytdlp_json(self, video_id, client, my_gen, cancel_event):
        cmd = fetchcmd.yt_dlp_video_json_cmd(video_id, client=client)
        if self._ytdlp_runner is not None:
            rc, stdout, stderr = self._ytdlp_runner(
                cmd, self.extract_timeout_seconds, cancel_event)
        else:
            rc, stdout, stderr = self._run_ytdlp_subprocess(
                cmd, my_gen, cancel_event)

        if cancel_event.is_set():
            raise CancelledError()

        if rc != 0:
            err_code, exit_code = fetchcmd.classify_video_ytdlp_error(stderr)
            if err_code == "paused":
                self._notify_rate_limited()
                until = self.paused_until_wall() or (self._wall_clock() + 3600)
                raise ytdata.YtDataError(
                    "paused", ytdata.format_paused_message(until))
            msg = fetchcmd.EXIT_TO_MESSAGE.get(exit_code)
            raise ytdata.YtDataError(err_code, msg)

        try:
            raw_data = json.loads(stdout or "")
        except ValueError:
            raise ytdata.YtDataError("youtube_changed")

        if not isinstance(raw_data, dict):
            raise ytdata.YtDataError("youtube_changed")
        self._validate_video_metadata(raw_data)
        return raw_data

    def _run_ytdlp_subprocess(self, cmd, my_gen, cancel_event):
        env = dict(os.environ)
        venv_bin = os.path.dirname(layout.YTDLP_BIN)
        env["PATH"] = venv_bin + os.pathsep + env.get("PATH", "")

        with self._lock:
            if my_gen != self._gen or cancel_event.is_set():
                raise CancelledError()
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
                start_new_session=True,
            )
            self._prep_proc = proc

        try:
            stdout, stderr = proc.communicate(
                timeout=self.extract_timeout_seconds)
            return proc.returncode, stdout, stderr
        except subprocess.TimeoutExpired:
            _kill_proc_group(proc, wait_sigterm=1.0)
            raise ytdata.YtDataError(
                "offline", "Video preparation timed out. Please try again.")
        finally:
            with self._lock:
                if self._prep_proc is proc:
                    self._prep_proc = None

    def _validate_video_metadata(self, raw_data):
        if raw_data.get("is_live") is True:
            raise ytdata.YtDataError("not_available", fetchcmd.VIDEO_LIVE_MESSAGE)
        live_status = str(raw_data.get("live_status") or "").lower()
        if live_status in ("is_live", "is_upcoming"):
            raise ytdata.YtDataError("not_available", fetchcmd.VIDEO_LIVE_MESSAGE)

        dur = raw_data.get("duration")
        if (not isinstance(dur, (int, float))
                or isinstance(dur, bool)
                or dur <= 0):
            raise ytdata.YtDataError(
                "not_available", fetchcmd.VIDEO_NO_DURATION_MESSAGE)
        if dur > float(self._max_duration):
            raise ytdata.YtDataError(
                "not_available", fetchcmd.VIDEO_TOO_LONG_MESSAGE)

    def _acquire_fetch_lock(self, cancel_event):
        parent = os.path.dirname(self.lock_path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        fd = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        deadline = self._clock() + self.lock_wait_seconds
        while True:
            if cancel_event.is_set():
                os.close(fd)
                raise CancelledError()
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return fd
            except OSError:
                if self._clock() >= deadline:
                    os.close(fd)
                    raise ytdata.YtDataError(
                        "offline", fetchcmd.BUSY_TIMEOUT_MESSAGE)
                if cancel_event.wait(timeout=0.1):
                    os.close(fd)
                    raise CancelledError()

    def _extract_normal_with_lock(self, video_id, my_gen, cancel_event):
        fd = self._acquire_fetch_lock(cancel_event)
        try:
            return self._run_ytdlp_json(video_id, None, my_gen, cancel_event)
        finally:
            try:
                fcntl.flock(fd, fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                os.close(fd)
            except OSError:
                pass

    # --- parallel probing of first 256 KB + last byte ------------------------

    def _fetch_range_with_retries(self, url, start, end, cancel_event=None):
        """Fetch [start, end] with up to FETCH_RETRIES tries on transient errors."""
        for attempt in range(FETCH_RETRIES):
            if cancel_event is not None and cancel_event.is_set():
                raise CancelledError()
            try:
                return self._fetcher.fetch_range(
                    url, start, end, cancel_event=cancel_event)
            except HttpFetchError:
                if attempt + 1 >= FETCH_RETRIES:
                    raise
                if cancel_event is not None:
                    if cancel_event.wait(timeout=0.1 * (attempt + 1)):
                        raise CancelledError()
                else:
                    time.sleep(0.1 * (attempt + 1))

    def _probe_single_track(self, url, filesize_hint, cancel_event):
        buf, total = self._fetch_range_with_retries(
            url, 0, INIT_PROBE_BYTES - 1, cancel_event=cancel_event)
        if not buf:
            raise ytdata.YtDataError("youtube_changed")
        if total is None and filesize_hint:
            total = int(filesize_hint)

        # Parse sidx (fetching additional prefix bytes if sidx extends past 256 KB).
        while True:
            try:
                mp4_idx = parse_mp4_sidx(buf)
                break
            except IncompleteIndexError as inc:
                if inc.needed_end <= len(buf):
                    raise ytdata.YtDataError("youtube_changed")
                more_start = len(buf)
                more_end = min(
                    inc.needed_end - 1, more_start + MAX_RANGE_BYTES - 1)
                extra, extra_total = self._fetch_range_with_retries(
                    url, more_start, more_end, cancel_event=cancel_event)
                if not extra:
                    raise ytdata.YtDataError("youtube_changed")
                if extra_total is not None:
                    total = extra_total
                buf = buf + extra

        # Determine file end for last-byte probe (always probe last byte so
        # visionos 403s on media ranges are detected before returning OK).
        last_seg = mp4_idx.segments[-1]
        seg_end = last_seg.offset + last_seg.size
        probe_total = total if (total is not None and total > 0) else seg_end
        if probe_total > 0:
            last_pos = probe_total - 1
            lb, lb_total = self._fetch_range_with_retries(
                url, last_pos, last_pos, cancel_event=cancel_event)
            if not lb:
                raise ytdata.YtDataError("youtube_changed")
            if lb_total is not None:
                probe_total = lb_total

        return mp4_idx, buf, probe_total

    def _probe_pair(self, v_fmt, a_fmt, cancel_event):
        """Probe video and audio first 256 KB + last byte simultaneously."""
        results = {}
        errors = {}

        def run_one(key, fmt):
            try:
                results[key] = self._probe_single_track(
                    fmt["url"], fmt.get("filesize"), cancel_event)
            except BaseException as exc:
                errors[key] = exc

        t_v = threading.Thread(
            target=run_one, args=("v", v_fmt), daemon=True)
        t_a = threading.Thread(
            target=run_one, args=("a", a_fmt), daemon=True)
        t_v.start()
        t_a.start()
        t_v.join()
        t_a.join()

        if errors:
            # Prioritize CancelledError, HttpRateLimitError, HttpForbiddenError.
            for cls in (CancelledError, HttpRateLimitError, HttpForbiddenError,
                        ytdata.YtDataError, StreamUrlError):
                for exc in errors.values():
                    if isinstance(exc, cls):
                        raise exc
            raise ytdata.YtDataError("offline")

        v_idx, v_buf, v_total = results["v"]
        a_idx, a_buf, a_total = results["a"]
        return {
            "v_url": v_fmt["url"],
            "v_index": v_idx,
            "v_probe_buf": v_buf,
            "v_total": v_total,
            "a_url": a_fmt["url"],
            "a_index": a_idx,
            "a_probe_buf": a_buf,
            "a_total": a_total,
            "width": v_fmt["width"],
            "height": v_fmt["height"],
            "itag": "%s+%s" % (v_fmt["format_id"], a_fmt["format_id"]),
        }

    # --- metadata cache helpers ----------------------------------------------

    def _get_cached_video(self, video_id):
        now_mono = self._clock()
        with self._lock:
            entry = self._meta_cache.get(video_id)
            if entry is None:
                return None
            if (now_mono - entry.fetched_at_mono) >= META_CACHE_TTL_SECONDS:
                self._meta_cache.pop(video_id, None)
                return None
            self._meta_cache.move_to_end(video_id)
            return entry

    def _store_cached_video(self, entry):
        with self._lock:
            self._meta_cache[entry.video_id] = entry
            self._meta_cache.move_to_end(entry.video_id)
            while len(self._meta_cache) > META_CACHE_MAX_VIDEOS:
                self._meta_cache.popitem(last=False)

    def _evict_cached_video(self, video_id):
        with self._lock:
            self._meta_cache.pop(video_id, None)

    # --- public API: POST /api/stream ----------------------------------------

    def prepare_stream(self, video_id, start=0.0, quality=DEFAULT_QUALITY):
        """Prepare a video stream and return the /api/stream response dict."""
        if not ids.is_video_id(video_id):
            raise ytdata.YtDataError("bad_request", "Invalid video ID.")
        start_s = parse_start_seconds(start, max_duration=self._max_duration)
        qual = parse_quality(quality)

        self._check_paused()
        my_gen, cancel_event = self._begin_new_generation()

        try:
            cached = self._get_cached_video(video_id)
            if cached is not None:
                probed = self._ensure_probed(
                    cached, qual, my_gen, cancel_event)
                # If a cached entry failed with 403, evict and fall through.
                if probed is None:
                    self._evict_cached_video(video_id)
                    cached = None

            if cached is None:
                self._consume_prepare_quota()
                cached, probed = self._extract_and_probe(
                    video_id, qual, my_gen, cancel_event)
                self._store_cached_video(cached)

            if cancel_event.is_set():
                raise CancelledError()

            v_seg = pick_video_segment(probed["v_index"].segments, start_s)
            k_seconds = v_seg.start_time
            a_seg = pick_audio_segment(probed["a_index"].segments, k_seconds)

            token = secrets.token_hex(16)
            prepared = _PreparedStream(
                token=token,
                video_id=video_id,
                title=cached.title,
                duration=cached.duration,
                width=probed["width"],
                height=probed["height"],
                itag=probed["itag"],
                k_seconds=k_seconds,
                v_url=probed["v_url"],
                v_index=probed["v_index"],
                v_start_idx=v_seg.index,
                v_probe_buf=probed["v_probe_buf"],
                v_total=probed["v_total"],
                a_url=probed["a_url"],
                a_index=probed["a_index"],
                a_start_idx=a_seg.index,
                a_probe_buf=probed["a_probe_buf"],
                a_total=probed["a_total"],
            )

            with self._lock:
                if my_gen != self._gen or cancel_event.is_set():
                    raise CancelledError()
                self._prepared = prepared

            self._log(
                "stream prepared id=%s quality=%s itag=%s start=%.3f"
                % (video_id, qual, prepared.itag, k_seconds)
            )
            return {
                "ok": True,
                "url": "/stream/%s.flv" % token,
                "start": round(k_seconds, 3),
                "duration": int(round(cached.duration)),
                "width": int(prepared.width),
                "height": int(prepared.height),
                "itag": prepared.itag,
                "title": cached.title,
            }
        except CancelledError:
            raise ytdata.YtDataError(
                "offline", "Stream preparation was replaced by a newer request.")
        except HttpRateLimitError:
            self._notify_rate_limited()
            until = self.paused_until_wall() or (self._wall_clock() + 3600)
            raise ytdata.YtDataError(
                "paused", ytdata.format_paused_message(until))
        except StreamUrlError:
            raise ytdata.YtDataError("youtube_changed")

    def _ensure_probed(self, cached, quality, my_gen, cancel_event):
        if quality in cached.probed:
            return cached.probed[quality]
        try:
            v_fmt, a_fmt = select_formats(cached.raw_data, quality=quality)
            probed = self._probe_pair(v_fmt, a_fmt, cancel_event)
            cached.probed[quality] = probed
            return probed
        except HttpForbiddenError:
            return None
        except ytdata.YtDataError:
            if not cached.used_normal_clients:
                return None
            raise

    def _extract_and_probe(self, video_id, quality, my_gen, cancel_event):
        """Try visionos first; fall back once to normal clients under lock."""
        used_normal = False
        raw_data = None
        need_fallback = False

        try:
            raw_data = self._run_ytdlp_json(
                video_id, fetchcmd.VIDEO_FAST_CLIENT, my_gen, cancel_event)
            v_fmt, a_fmt = select_formats(raw_data, quality=quality)
            probed = self._probe_pair(v_fmt, a_fmt, cancel_event)
        except HttpForbiddenError:
            self._log("stream visionos 403 id=%s; falling back to normal clients"
                      % video_id)
            need_fallback = True
        except ytdata.YtDataError as exc:
            # Fall back only when visionos lacks usable formats / failed extract.
            if exc.code in ("youtube_changed", "not_available") and exc.message not in (
                fetchcmd.VIDEO_NEEDS_LOGIN_MESSAGE,
                fetchcmd.VIDEO_TOO_LONG_MESSAGE,
                fetchcmd.VIDEO_LIVE_MESSAGE,
                fetchcmd.VIDEO_NO_DURATION_MESSAGE,
            ):
                self._log("stream visionos %s id=%s; falling back to normal clients"
                          % (exc.code, video_id))
                need_fallback = True
            else:
                raise

        if need_fallback:
            used_normal = True
            # YouTube hands the normal clients dead (403) addresses on some
            # extractions and good ones on the next: ask a few times.
            for attempt in range(1, NORMAL_EXTRACT_ATTEMPTS + 1):
                raw_data = self._extract_normal_with_lock(
                    video_id, my_gen, cancel_event)
                v_fmt, a_fmt = select_formats(raw_data, quality=quality)
                try:
                    probed = self._probe_pair(v_fmt, a_fmt, cancel_event)
                    break
                except HttpForbiddenError:
                    self._log("stream 403 id=%s attempt=%d" % (video_id, attempt))
                    if attempt == NORMAL_EXTRACT_ATTEMPTS:
                        raise ytdata.YtDataError(
                            "not_available",
                            "YouTube refused this video's data. Try it again "
                            "in a minute.")

        title = ids.clean_text(raw_data.get("title")) or video_id
        duration = float(raw_data.get("duration"))
        entry = _CachedVideo(
            video_id=video_id,
            title=title,
            duration=duration,
            raw_data=raw_data,
            fetched_at_mono=self._clock(),
            used_normal_clients=used_normal,
        )
        entry.probed[quality] = probed
        return entry, probed

    # --- public API: GET /stream/<token>.flv ---------------------------------

    def open_stream(self, token):
        """Start streaming for `token`, ending any previous stream.

        Returns (ActiveStream, stdout_fileobj) or (None, None) if token is unknown.
        """
        with self._lock:
            prep = self._prepared
            if prep is None or prep.token != token:
                return None, None
            old_cancel = self._prep_cancel
            old_proc = self._prep_proc
            old_stream = self._active_stream
            self._prep_proc = None
            self._active_stream = None
        if old_proc is not None:
            old_cancel.set()
            _kill_proc_group(old_proc, wait_sigterm=1.0)
        if old_stream is not None:
            old_stream.stop()

        stream = ActiveStream(
            prep,
            fetcher=self._fetcher,
            ffmpeg_bin=self.ffmpeg_bin,
            on_log=self._log,
            on_rate_limited=self._notify_rate_limited,
            on_cache_invalidate=lambda vid=prep.video_id: self._evict_cached_video(vid),
        )
        stdout = stream.start()

        superseded = False
        with self._lock:
            if self._prepared is not prep:
                superseded = True
            else:
                self._active_stream = stream
        if superseded:
            stream.stop()
            try:
                stdout.close()
            except Exception:
                pass
            return None, None
        return stream, stdout

    def release_stream(self, stream):
        """Stop `stream` and clear it if it is still the active stream."""
        with self._lock:
            if self._active_stream is stream:
                self._active_stream = None
        stream.stop()

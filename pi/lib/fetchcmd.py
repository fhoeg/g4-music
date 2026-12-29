# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Build the yt-dlp / ffprobe / ffmpeg command lines for g4-fetch.

Standard library only.  Every command is a *list* of arguments, never a
shell string.  Kept separate from g4-fetch so the unit
tests on this Mac can check the exact arguments without yt-dlp installed.
"""

import os
import re
from urllib.parse import quote_plus

import layout

# Format order: itag 141 (256 kbps AAC-LC) first,
# itag 140 (128 kbps AAC-LC) as the accepted fallback.  Never Opus, never
# itag 139 (HE-AAC).
FORMAT_SPEC = "141/140"

# This client needs no JavaScript solving: about 3 to 4 s on the Pi 5
# (about 6 s on the Pi 3).  When it yields nothing or 403, yt-dlp's own
# default clients are tried once under work/fetch.lock.
VIDEO_FAST_CLIENT = "visionos"
VIDEO_MAX_DURATION = 10800

# Clients g4-fetch --client may try, for phase D's format search
# Allowed yt-dlp player client keys for --client overrides.
ALLOWED_CLIENTS = ("web_music", "tv_downgraded", "web", "tv",
                   "web_embedded", "android", "ios")

# Exit codes shared between g4-fetch and fetchqueue.
EXIT_OK = 0
EXIT_INTERNAL = 1
EXIT_BAD_REQUEST = 2
EXIT_LOGIN_REQUIRED = 10
EXIT_NOT_AVAILABLE = 11
EXIT_PAUSED = 12
EXIT_OFFLINE = 13
EXIT_YOUTUBE_CHANGED = 14
EXIT_DISK_FULL = 15
EXIT_BUSY = 16
EXIT_VIDEO_NEEDS_LOGIN = 20
EXIT_VIDEO_TOO_LONG = 21
EXIT_VIDEO_LIVE = 22
EXIT_VIDEO_NO_DURATION = 23
EXIT_CHANNEL_NO_VIDEOS = 24
EXIT_INTERRUPTED = 130
EXIT_TERMINATED = 143

VIDEO_NEEDS_LOGIN_MESSAGE = (
    "This video needs a login, which the video player does not use."
)
VIDEO_TOO_LONG_MESSAGE = (
    "This video is longer than 3 hours and cannot be played."
)
VIDEO_LIVE_MESSAGE = (
    "Live streams are not supported by G4 Video."
)
VIDEO_NO_DURATION_MESSAGE = (
    "This video has no known length and cannot be played."
)
CHANNEL_NO_VIDEOS_MESSAGE = (
    "This channel has no videos."
)
BUSY_TIMEOUT_MESSAGE = (
    "Another download took too long; please try again."
)

EXIT_TO_ERROR = {
    EXIT_BAD_REQUEST: "bad_request",
    EXIT_LOGIN_REQUIRED: "login_required",
    EXIT_NOT_AVAILABLE: "not_available",
    EXIT_PAUSED: "paused",
    EXIT_OFFLINE: "offline",
    EXIT_YOUTUBE_CHANGED: "youtube_changed",
    EXIT_DISK_FULL: "disk_full",
    EXIT_BUSY: "offline",
    EXIT_VIDEO_NEEDS_LOGIN: "not_available",
    EXIT_VIDEO_TOO_LONG: "not_available",
    EXIT_VIDEO_LIVE: "not_available",
    EXIT_VIDEO_NO_DURATION: "not_available",
    EXIT_CHANNEL_NO_VIDEOS: "not_available",
    EXIT_INTERNAL: "internal",
}

EXIT_TO_MESSAGE = {
    EXIT_BUSY: BUSY_TIMEOUT_MESSAGE,
    EXIT_VIDEO_NEEDS_LOGIN: VIDEO_NEEDS_LOGIN_MESSAGE,
    EXIT_VIDEO_TOO_LONG: VIDEO_TOO_LONG_MESSAGE,
    EXIT_VIDEO_LIVE: VIDEO_LIVE_MESSAGE,
    EXIT_VIDEO_NO_DURATION: VIDEO_NO_DURATION_MESSAGE,
    EXIT_CHANNEL_NO_VIDEOS: CHANNEL_NO_VIDEOS_MESSAGE,
}

_DEFAULT_COOKIES = object()


def validate_client(name):
    """Raise ValueError unless name is one of the allowed clients."""
    if name is None:
        return None
    if name not in ALLOWED_CLIENTS:
        raise ValueError("unknown player client %r; allowed: %s"
                         % (name, ", ".join(ALLOWED_CLIENTS)))
    return name


def _client_args(client):
    validate_client(client)
    if not client:
        return []
    return ["--extractor-args", "youtube:player_client=" + client]


def _cookie_args(cookie_file):
    if cookie_file is _DEFAULT_COOKIES:
        return ["--cookies", layout.COOKIE_FILE]
    if cookie_file:
        return ["--cookies", cookie_file]
    return []


def yt_dlp_cmd(video_id, out_dir, client=None, cookie_file=_DEFAULT_COOKIES):
    """Download one track into out_dir, no fixup, no config, no playlist.

    The pre_process print records when extraction finished, so g4-fetch
    can report extraction and download times separately without a second
    YouTube request.
    """
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--no-playlist",
    ] + _cookie_args(cookie_file) + [
        "--cache-dir", layout.CACHE_DIR,
        "--fixup", "never",
        "-f", FORMAT_SPEC,
        "--no-progress",
        # --print would silence yt-dlp, hiding "larger than max-filesize".
        "--no-quiet",
        "--print", "pre_process:EXTRACT_AT=%(epoch)s",
        "--print", "after_move:FORMAT=%(format_id)s",
        "--print", "after_move:DURATION=%(duration)s",
        "--print", "after_move:TITLE=%(title).200s",
        "--print", "after_move:ARTIST=%(artist,uploader).200s",
        "--print", "after_move:ALBUM=%(album).200s",
    ] + _client_args(client) + [
        "-o", os.path.join(out_dir, video_id + ".%(ext)s"),
        _watch_url(video_id),
    ]


def yt_dlp_json_cmd(video_id, client=None, cookie_file=_DEFAULT_COOKIES):
    """Dump the format list as JSON (used by g4-fetch --diagnose)."""
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--no-playlist",
    ] + _cookie_args(cookie_file) + [
        "--cache-dir", layout.CACHE_DIR,
        "--simulate",
        "-J",
    ] + _client_args(client) + [
        _watch_url(video_id),
    ]


def yt_dlp_verbose_cmd(video_id, client=None, cookie_file=_DEFAULT_COOKIES):
    """A verbose simulate run; g4-fetch --diagnose filters its output."""
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--no-playlist",
    ] + _cookie_args(cookie_file) + [
        "--cache-dir", layout.CACHE_DIR,
        "--simulate",
        "--verbose",
    ] + _client_args(client) + [
        _watch_url(video_id),
    ]


def ffprobe_cmd(path):
    return [
        "ffprobe",
        "-v", "error",
        "-print_format", "json",
        "-show_format",
        "-show_streams",
        path,
    ]


def ffmpeg_repack_cmd(src, dst, title, artist):
    """Repackage without re-encoding, movie atom in front (Fast Start).

    yt-dlp's own m4a fixup runs ffmpeg with stream copy but does not move
    the index to the front, so g4-fetch does it itself.
    -f ipod produces an MPEG-4 audio file iTunes understands.
    """
    return [
        "ffmpeg", "-nostdin", "-y", "-v", "error",
        "-i", src,
        "-map", "0:a:0",
        "-c:a", "copy",
        "-metadata", "title=%s" % title,
        "-metadata", "artist=%s" % artist,
        "-movflags", "+faststart",
        "-f", "ipod",
        dst,
    ]


def ffmpeg_mp3_cmd(src, dst):
    """The MP3 320 kbps fallback."""
    return [
        "ffmpeg", "-nostdin", "-y", "-v", "error",
        "-i", src,
        "-map", "0:a:0",
        "-c:a", "libmp3lame",
        "-b:a", "320k",
        dst,
    ]


def _watch_url(video_id):  # noqa: D401  (late import keeps the graph flat)
    # Imported late to keep the import graph flat and the tests simple.
    import ids
    return ids.watch_url(video_id)


def _youtube_watch_url(video_id):
    import ids
    return ids.youtube_watch_url(video_id)


def yt_dlp_video_json_cmd(video_id, client=None):
    """Extract YouTube video metadata + format list as JSON WITHOUT cookies.

    Never passes --cookies or --cookies-from-browser.
    """
    url = _youtube_watch_url(video_id)
    cmd = [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--no-playlist",
        "--cache-dir", layout.CACHE_DIR,
        "--no-warnings",
        "--skip-download",
        "-J",
    ]
    if client:
        cmd.extend(["--extractor-args", "youtube:player_client=%s" % client])
    cmd.extend(["--", url])
    return cmd


def yt_dlp_video_search_cmd(query, limit=20, page=1):
    """Search YouTube videos via yt-dlp WITHOUT cookies.

    Uses '--' before 'ytsearchN:<query>' so search text like '--exec x'
    is never parsed as a yt-dlp option.
    """
    import ids
    q = ids.validate_search_query(query)
    n = max(1, min(50, int(limit)))
    p = max(1, int(page))
    start = (p - 1) * n + 1
    end = p * n
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--flat-playlist",
        "--dump-single-json",
        "--no-warnings",
        "--skip-download",
        "--cache-dir", layout.CACHE_DIR,
        "--extractor-args", "youtubetab:approximate_date",
        "--playlist-items", "%d:%d" % (start, end),
        "--",
        "ytsearch%d:%s" % (end, q),
    ]


def yt_dlp_channel_search_cmd(query, limit=20, page=1):
    """Search YouTube channels via yt-dlp WITHOUT cookies.

    URL-encodes search text so '&sp=' or special chars cannot alter the URL,
    and places '--' before the URL.
    """
    import ids
    q = ids.validate_search_query(query)
    n = max(1, min(50, int(limit)))
    p = max(1, int(page))
    start = (p - 1) * n + 1
    end = p * n
    url = (
        "https://www.youtube.com/results?search_query=%s&sp=EgIQAg%%3D%%3D"
        % quote_plus(q)
    )
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--flat-playlist",
        "--dump-single-json",
        "--no-warnings",
        "--skip-download",
        "--cache-dir", layout.CACHE_DIR,
        "--playlist-items", "%d:%d" % (start, end),
        "--",
        url,
    ]


def yt_dlp_channel_videos_cmd(channel_id, limit=30, page=1):
    """List videos of a YouTube channel via yt-dlp WITHOUT cookies.

    Validates channel_id (UC[A-Za-z0-9_-]{22}) and constructs the URL itself.
    """
    import ids
    url = ids.youtube_channel_videos_url(channel_id)
    n = max(1, min(50, int(limit)))
    p = max(1, int(page))
    start = (p - 1) * n + 1
    end = p * n
    return [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--flat-playlist",
        "--dump-single-json",
        "--no-warnings",
        "--skip-download",
        "--cache-dir", layout.CACHE_DIR,
        "--extractor-args", "youtubetab:approximate_date",
        "--playlist-items", "%d:%d" % (start, end),
        "--",
        url,
    ]


def yt_dlp_playlist_probe_cmd(url, cookie_file, playlist_end=None):
    """Read-only flat playlist listing for g4-probe --video (uses cookie copy)."""
    if not cookie_file:
        raise ValueError("cookie_file is required for playlist probe")
    cmd = [
        layout.YTDLP_BIN,
        "--ignore-config",
        "--flat-playlist",
        "--dump-single-json",
        "--no-warnings",
        "--skip-download",
        "--cookies", cookie_file,
        "--cache-dir", layout.CACHE_DIR,
    ]
    if playlist_end is not None:
        cmd.extend(["--playlist-end", str(int(playlist_end))])
    cmd.extend(["--", url])
    return cmd


# --- --diagnose output filtering ---------------------------------------------

# yt-dlp reports its client progress on BOTH streams, with wording like
#   "Downloading web music client config",
#   "Downloading web music player API JSON",
#   "Downloading tv samsung client config",
#   "Downloading ios music API JSON".
# The full verbose log can contain sensitive data, so --diagnose prints
# only lines matching this allowlist, plus the Premium line.
_DIAGNOSE_LINE_RE = re.compile(
    r"Downloading .*(client|player|music)"
    r"|Detected YouTube Premium subscription",
    re.I,
)


def diagnose_lines(text):
    """The allowlisted lines of a verbose yt-dlp run, in order."""
    for raw in (text or "").splitlines():
        line = raw.strip()
        if not line or line.startswith("[download]"):
            continue
        if _DIAGNOSE_LINE_RE.search(line):
            yield line


def classify_ytdlp_error(stderr, login_lost=False):
    """Map yt-dlp stderr text to (error_code, exit_code).

    Priority:
    1. rate-limited / not a bot -> paused (1 hour)
    2. login_lost or auth failure -> login_required
    3. unavailable / private / geo-blocked -> not_available
    4. network / DNS / timeout -> offline
    5. format missing / extractor / JS challenge -> youtube_changed
    6. fallback -> internal
    """
    low = (stderr or "").lower()
    if any(p in low for p in (
        "rate-limited", "rate limit", "too many requests",
        "http error 429", "not a bot",
    )):
        return "paused", EXIT_PAUSED
    if login_lost or any(p in low for p in (
        "cookies are no longer valid",
        "http error 401",
        "login required",
        "sign in to view",
    )):
        return "login_required", EXIT_LOGIN_REQUIRED
    if any(p in low for p in (
        "video unavailable",
        "private video",
        "this video is private",
        "removed by the uploader",
        "no longer available",
        "not available in your country",
        "blocked it in your country",
        "copyright claim",
        "been removed",
        "this live event will begin",
        "premieres in",
        "sign in to confirm your age",
    )):
        return "not_available", EXIT_NOT_AVAILABLE
    if any(p in low for p in (
        "temporary failure in name resolution",
        "failed to resolve",
        "getaddrinfo failed",
        "network is unreachable",
        "connection refused",
        "connection reset",
        "timed out",
        "urlopen error",
        "no route to host",
        "unable to download webpage",
        "unable to download api page",
    )):
        return "offline", EXIT_OFFLINE
    if any(p in low for p in (
        "http error 403",
        "requested format is not available",
        "unable to extract",
        "js challenge",
        "sig function",
        "nsig",
        "sabr",
    )):
        return "youtube_changed", EXIT_YOUTUBE_CHANGED
    return "internal", EXIT_INTERNAL


def classify_video_ytdlp_error(stderr):
    """Map yt-dlp stderr for cookie-free video search/fetch to (error_code, exit_code).

    Priority:
    1. rate-limited / not a bot -> paused (pauses both queues; no cookie retry)
    2. needs login / age-restricted / members-only -> not_available (EXIT_VIDEO_NEEDS_LOGIN)
    3. live event / premiere -> not_available (EXIT_VIDEO_LIVE)
    4. other unavailable / private / geo-blocked -> not_available
    5. network / DNS / timeout -> offline
    6. format missing / extractor / 403 / JS challenge -> youtube_changed
    7. fallback -> internal
    """
    low = (stderr or "").lower()
    if any(p in low for p in (
        "rate-limited", "rate limit", "too many requests",
        "http error 429", "not a bot",
    )):
        return "paused", EXIT_PAUSED
    if any(p in low for p in (
        "sign in to confirm your age",
        "login required",
        "sign in to view",
        "members-only",
        "members only",
        "join this channel",
        "http error 401",
        "authentication required",
        "use --cookies",
        "cookies-from-browser",
    )):
        return "not_available", EXIT_VIDEO_NEEDS_LOGIN
    if any(p in low for p in (
        "this live event will begin",
        "premieres in",
        "live stream recording is not available",
        "this live stream",
    )):
        return "not_available", EXIT_VIDEO_LIVE
    if any(p in low for p in (
        "does not have a videos tab",
        "this channel has no videos",
    )):
        return "not_available", EXIT_CHANNEL_NO_VIDEOS
    if any(p in low for p in (
        "video unavailable",
        "private video",
        "this video is private",
        "removed by the uploader",
        "no longer available",
        "not available in your country",
        "blocked it in your country",
        "copyright claim",
        "been removed",
    )):
        return "not_available", EXIT_NOT_AVAILABLE
    if any(p in low for p in (
        "temporary failure in name resolution",
        "failed to resolve",
        "getaddrinfo failed",
        "network is unreachable",
        "connection refused",
        "connection reset",
        "timed out",
        "urlopen error",
        "no route to host",
        "unable to download webpage",
        "unable to download api page",
    )):
        return "offline", EXIT_OFFLINE
    if any(p in low for p in (
        "http error 403",
        "requested format is not available",
        "unable to extract",
        "js challenge",
        "sig function",
        "nsig",
        "sabr",
    )):
        return "youtube_changed", EXIT_YOUTUBE_CHANGED
    return "internal", EXIT_INTERNAL

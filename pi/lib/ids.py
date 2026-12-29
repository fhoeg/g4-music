# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Parse and validate YouTube video IDs and watch URLs.

Standard library only.  g4-fetch accepts *only* a bare 11-character video
ID or a watch link on music.youtube.com / (www.)youtube.com; everything
else is refused.
"""

import re
from urllib.parse import parse_qs, urlsplit

_ID_RE = re.compile(r"\A[A-Za-z0-9_-]{11}\Z")
_CHANNEL_ID_RE = re.compile(r"\AUC[A-Za-z0-9_-]{22}\Z")
_PLAYLIST_ID_RE = re.compile(r"\A[A-Za-z0-9_-]{2,64}\Z")
_URL_RE = re.compile(r"https?://\S+", re.I)

_ALLOWED_HOSTS = ("music.youtube.com", "www.youtube.com", "youtube.com")

MAX_SEARCH_LEN = 200
MAX_NEXT_IDS = 10
MAX_THUMB_IDS = 30


class VideoIdError(ValueError):
    """Raised for anything that is not a valid ID or an accepted watch URL."""


class ChannelIdError(ValueError):
    """Raised for an invalid YouTube channel ID."""


class PlaylistIdError(ValueError):
    """Raised for an invalid YouTube Music playlist ID."""


class SearchQueryError(ValueError):
    """Raised for an invalid search query."""


def is_video_id(text):
    """True if text is exactly an 11-character YouTube video ID."""
    return bool(isinstance(text, str) and _ID_RE.match(text))


def is_channel_id(text):
    """True if text matches UC[A-Za-z0-9_-]{22}."""
    return bool(isinstance(text, str) and _CHANNEL_ID_RE.match(text))


def parse_channel_id(text):
    """Validate and return a YouTube channel ID, or raise ChannelIdError."""
    if not is_channel_id(text):
        raise ChannelIdError("invalid channel ID")
    return text


def parse_thumb_ids(text, max_count=MAX_THUMB_IDS):
    """Parse comma-separated video or channel IDs (1..max_count)."""
    if not isinstance(text, str) or not text.strip():
        raise VideoIdError("ids parameter is required")
    parts = text.split(",")
    if len(parts) > max_count:
        raise VideoIdError("too many IDs (maximum %d)" % max_count)
    result = []
    seen = set()
    for part in parts:
        if not (is_video_id(part) or is_channel_id(part)):
            raise VideoIdError("invalid ID in ids list")
        if part not in seen:
            seen.add(part)
            result.append(part)
    return result


def is_playlist_id(text):
    """True if text matches [A-Za-z0-9_-]{2,64}."""
    return bool(isinstance(text, str) and _PLAYLIST_ID_RE.match(text))


def parse_playlist_id(text):
    """Validate and return a playlist ID, or raise PlaylistIdError."""
    if not isinstance(text, str) or not _PLAYLIST_ID_RE.match(text):
        raise PlaylistIdError("invalid playlist ID")
    return text


def has_control_chars(text):
    """True if text contains C0/C1 control characters or lone surrogates."""
    for ch in text:
        code = ord(ch)
        if (code < 0x20 or code == 0x7F or 0x80 <= code <= 0x9F
                or 0xD800 <= code <= 0xDFFF or code in (0xFFFE, 0xFFFF)):
            return True
    return False


def validate_search_query(text):
    """Validate search text: 1..200 chars, no control chars (section 5)."""
    if not isinstance(text, str):
        raise SearchQueryError("search query must be text")
    if len(text) > MAX_SEARCH_LEN:
        raise SearchQueryError(
            "search query is too long (maximum %d characters)" % MAX_SEARCH_LEN)
    if has_control_chars(text):
        raise SearchQueryError("search query contains control characters")
    stripped = text.strip()
    if not stripped:
        raise SearchQueryError("search query is empty")
    return stripped


def parse_next_ids(text, max_count=MAX_NEXT_IDS):
    """Parse comma-separated `next` video IDs (up to max_count)."""
    if text is None or text == "":
        return []
    if not isinstance(text, str):
        raise VideoIdError("next must be text")
    parts = text.split(",")
    if len(parts) > max_count:
        raise VideoIdError(
            "too many next IDs (maximum %d)" % max_count)
    result = []
    for part in parts:
        if not is_video_id(part):
            raise VideoIdError("invalid video ID in next list")
        result.append(part)
    return result


def clean_text(text):
    """Clean untrusted text for safe XML 1.0 plist and display output.

    Replaces whitespace control characters (\\t, \\r, \\n) with spaces,
    strips all other C0/C1 control characters, lone surrogates, and
    XML 1.0 non-characters (U+FFFE, U+FFFF).
    """
    if text is None:
        return ""
    if not isinstance(text, str):
        text = str(text)
    out = []
    for ch in text:
        code = ord(ch)
        if ch in ("\t", "\r", "\n"):
            out.append(" ")
        elif (code < 0x20 or code == 0x7F or 0x80 <= code <= 0x9F
              or 0xD800 <= code <= 0xDFFF or code in (0xFFFE, 0xFFFF)):
            continue
        else:
            out.append(ch)
    return "".join(out).strip()


def clean_plist_value(obj):
    """Recursively sanitize a structure for plistlib / JSON output.

    - Strings are cleaned for XML 1.0 validity.
    - Binary bytes/bytearray values pass through as bytes (XML plist <data>).
    - Dict entries whose value is None are omitted (plistlib refuses None).
    - Lists omit None items and clean remaining elements.
    """
    if isinstance(obj, str):
        return clean_text(obj)
    if isinstance(obj, (bytes, bytearray)):
        return bytes(obj)
    if isinstance(obj, bool) or isinstance(obj, int) or isinstance(obj, float):
        return obj
    if isinstance(obj, dict):
        cleaned = {}
        for k, v in obj.items():
            if v is None:
                continue
            cleaned[clean_text(str(k))] = clean_plist_value(v)
        return cleaned
    if isinstance(obj, (list, tuple)):
        return [clean_plist_value(v) for v in obj if v is not None]
    return clean_text(str(obj))


def redact_urls(text):
    """Replace http(s) URLs with [url] for safe logging (section 5)."""
    if not text:
        return ""
    return _URL_RE.sub("[url]", str(text))


def parse_video_id(text):
    """Return the 11-character video ID, or raise VideoIdError."""
    if not isinstance(text, str) or not text.strip():
        raise VideoIdError("empty input: give an 11-character video ID or a "
                           "music.youtube.com watch link")
    text = text.strip()

    # A bare ID is the simplest accepted form.
    if _ID_RE.match(text):
        return text

    try:
        parts = urlsplit(text)
    except ValueError:
        # e.g. 'http://[' - urlsplit refuses malformed brackets
        raise VideoIdError("malformed URL: %r" % _short(text))
    if parts.scheme not in ("http", "https"):
        raise VideoIdError(
            "not a video ID and not an http(s) URL: %r" % _short(text))
    if parts.username or parts.password:
        raise VideoIdError("URLs with user info are not accepted")
    try:
        port = parts.port  # raises ValueError for a non-numeric port
    except ValueError:
        raise VideoIdError("malformed URL: the port is not a number")
    if port is not None:
        raise VideoIdError("URLs with a port number are not accepted")
    host = (parts.hostname or "").lower()
    if host not in _ALLOWED_HOSTS:
        raise VideoIdError(
            "only music.youtube.com and youtube.com links are accepted, "
            "not %r" % _short(text))
    if parts.path.split(";")[0] != "/watch":
        raise VideoIdError(
            "only /watch links are accepted, not %r" % _short(text))
    query = parse_qs(parts.query, keep_blank_values=True)
    values = query.get("v", [])
    if len(values) != 1 or not _ID_RE.match(values[0]):
        raise VideoIdError("the link has no valid 11-character v= parameter")
    return values[0]


def watch_url(video_id):
    """The canonical music.youtube.com URL for a video ID."""
    if not is_video_id(video_id):
        raise VideoIdError("not a valid video ID: %r" % _short(video_id))
    return "https://music.youtube.com/watch?v=" + video_id


def youtube_watch_url(video_id):
    """The canonical www.youtube.com URL for a video ID (G4 Video)."""
    if not is_video_id(video_id):
        raise VideoIdError("not a valid video ID: %r" % _short(video_id))
    return "https://www.youtube.com/watch?v=" + video_id


def youtube_channel_videos_url(channel_id):
    """The canonical www.youtube.com/channel/<ID>/videos URL."""
    cid = parse_channel_id(channel_id)
    return "https://www.youtube.com/channel/" + cid + "/videos"


def _short(text, limit=60):
    text = str(text)
    return text if len(text) <= limit else text[: limit - 1] + "…"

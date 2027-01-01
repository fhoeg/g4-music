# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Plain-text validation and Tiger-safe Markdown/emoji filtering (stdlib only)."""

import re

_FENCE_RE = re.compile(r"```[A-Za-z0-9_+-]*\n?")
_LINK_RE = re.compile(r"!?\[([^\]]*)\]\(([^)\s]+)\)")
_HEADING_RE = re.compile(r"(?m)^[ \t]{0,3}#{1,6}[ \t]+")
_BOLD_STAR_RE = re.compile(r"\*\*([^\n*]+?)\*\*")
_BOLD_UNDER_RE = re.compile(r"__([^\n_]+?)__")
_ITALIC_STAR_RE = re.compile(r"(?<!\*)\*([^\n*]+?)\*(?!\*)")
_INLINE_CODE_RE = re.compile(r"`([^`\n]+)`")
_BULLET_RE = re.compile(r"(?m)^([ \t]*)[*•][ \t]+")


def _is_disallowed_char(ch):
    """True for control chars (except LF/TAB) and emoji/astral symbols Tiger cannot draw."""
    code = ord(ch)
    if ch in ("\n", "\t"):
        return False
    if code < 0x20 or code == 0x7F or (0x80 <= code <= 0x9F):
        return True
    if 0xD800 <= code <= 0xDFFF or code in (0xFFFE, 0xFFFF):
        return True
    # Astral plane (all modern emoji, pictographs, flags, etc.)
    if code >= 0x10000:
        return True
    # Variation selectors, ZWJ, keycap combiner
    if code in (0x200D, 0x20E3, 0xFE0E, 0xFE0F):
        return True
    # BMP emoji / dingbats / misc symbols Tiger fonts lack
    if (0x2600 <= code <= 0x27BF) or (0x2B00 <= code <= 0x2BFF):
        return True
    return False


def strip_emoji_and_controls(text):
    """Remove emoji, astral characters, and XML-unsafe control chars; keep umlauts/UTF-8."""
    if not text:
        return ""
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    return "".join(ch for ch in text if not _is_disallowed_char(ch))


def filter_assistant_text(text):
    """Convert assistant text to clean plain text without Markdown or emoji.

    Preserves leading/trailing whitespace so incremental streamed deltas join cleanly.
    """
    if not text:
        return ""
    s = strip_emoji_and_controls(text)
    s = _FENCE_RE.sub("", s)
    s = _LINK_RE.sub(lambda m: ("%s (%s)" % (m.group(1), m.group(2))) if m.group(1) else m.group(2), s)
    s = _HEADING_RE.sub("", s)
    s = _BOLD_STAR_RE.sub(r"\1", s)
    s = _BOLD_UNDER_RE.sub(r"\1", s)
    s = _ITALIC_STAR_RE.sub(r"\1", s)
    s = _INLINE_CODE_RE.sub(r"\1", s)
    s = _BULLET_RE.sub(r"\1- ", s)
    # Remove any leftover stray backticks from split code spans
    s = s.replace("`", "")
    return s


def validate_user_message(text, max_chars=4000):
    """Validate and clean an incoming user chat message.

    Returns (cleaned_text, error_code, error_message).
    Messages starting with '/' or '@' are preserved verbatim as plain text.
    """
    if not isinstance(text, str):
        return None, "bad_request", "Message text is required."
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    if len(normalized) > max_chars:
        return None, "message_too_long", (
            "Message is too long (maximum %d characters)." % max_chars
        )
    cleaned = "".join(
        ch for ch in normalized
        if ch in ("\n", "\t") or (
            ord(ch) >= 0x20 and ord(ch) != 0x7F
            and not (0x80 <= ord(ch) <= 0x9F)
            and not (0xD800 <= ord(ch) <= 0xDFFF)
            and ord(ch) not in (0xFFFE, 0xFFFF)
        )
    )
    if not cleaned.strip():
        return None, "empty_message", "Message must not be empty."
    if len(cleaned) > max_chars:
        return None, "message_too_long", (
            "Message is too long (maximum %d characters)." % max_chars
        )
    return cleaned, None, None

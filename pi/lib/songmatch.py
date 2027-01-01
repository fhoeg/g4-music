# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Offline song matching for playlist lookups (plain stdlib Python).

Compares a requested (artist, title) against extracted YouTube Music track
candidates:
- Ignores case, accents, punctuation, brackets, "feat." and "remastered".
- Requires the title to match and the artist to share a real word (ignoring
  "the", "trio", "quartet", "orchestra", etc.).
- Prefers versions without "live", "karaoke", "cover", or "tribute" unless
  explicitly asked for.
- Requires playable=True and duration between 30 s and 20 min (1200 s).
"""

import re
import unicodedata

MIN_TRACK_DURATION = 30
MAX_TRACK_DURATION = 1200
NORMAL_MIN_DURATION = 90
PROMO_CUT_ALWAYS_UNDER = 60

_SPECIAL_FOLD = {
    "\u00df": "ss",  # ß
    "\u00f8": "o",   # ø
    "\u00d8": "o",   # Ø
    "\u00e6": "ae",  # æ
    "\u00c6": "ae",  # Æ
    "\u0153": "oe",  # œ
    "\u0152": "oe",  # Œ
    "\u0142": "l",   # ł
    "\u0141": "l",   # Ł
    "\u0111": "d",   # đ
    "\u0110": "d",   # Đ
    "\u00f0": "d",   # ð
    "\u00d0": "d",   # Ð
    "\u00fe": "th",  # þ
    "\u00de": "th",  # Þ
}

_APOSTROPHE_RE = re.compile(r"['\u2019\u2018`]")
_BRACKETS_RE = re.compile(r"\([^)]*\)|\[[^\]]*\]|\{[^}]*\}")
_FEAT_TAIL_RE = re.compile(r"\b(?:feat\.?|ft\.?|featuring)\b.*$")
_DASH_SPLIT_RE = re.compile(r"\s+[-–—]\s+")
_COLON_SPLIT_RE = re.compile(r"[:\uff1a]", re.UNICODE)
_EDITION_CUE_RE = re.compile(
    r"\b(?:remaster(?:ed)?|mono|stereo|version|edit|mix|deluxe|bonus|single|"
    r"album|live|original|anniversary|audio|official|hd|hq|feat|ft|featuring|"
    r"radio|extended|acoustic|demo|alternate|karaoke|cover|tribute|"
    r"(?:19|20)\d{2})\b"
)
_REMASTER_RE = re.compile(r"\b(?:(?:19|20)\d{2}\s+)?remaster(?:ed)?(?:\s+(?:19|20)\d{2})?\b")
_VERSION_TAG_RE = re.compile(r"\b(live|karaoke|cover|tribute)\b")

ARTIST_STOPWORDS = frozenset((
    "the", "a", "an", "and", "of", "in", "on", "at", "by", "for", "with",
    "feat", "ft", "featuring", "vs", "versus", "presents", "pres",
    "band", "trio", "quartet", "quintet", "sextet", "septet", "octet",
    "ensemble", "orchestra", "philharmonic", "symphony", "choir", "chorus",
    "group", "collective", "project", "experience", "allstars", "stars",
    "combo", "big", "jazz", "music", "sound", "sounds", "singers",
    "players", "brothers", "sisters", "jr", "sr", "ii", "iii",
    "his", "her", "their", "its", "der", "die", "das", "und", "le", "la",
    "les", "et", "el", "los", "las", "de", "del", "du", "van", "von",
))


def _strip_latin_greek_accents(text):
    """Strip combining diacritics on Latin and Greek letters while keeping
    non-Latin marks (e.g. Japanese dakuten, Devanagari/Thai/Arabic vowel marks)
    intact."""
    out = []
    for ch in text:
        decomp = unicodedata.normalize("NFKD", ch)
        if len(decomp) > 1:
            base_name = unicodedata.name(decomp[0], "")
            if "LATIN" in base_name or "GREEK" in base_name:
                out.append("".join(c for c in decomp if not unicodedata.combining(c)))
                continue
        out.append(ch)
    return "".join(out)


def _alnum_words(text):
    """Replace punctuation/symbols with spaces, keeping Unicode letters,
    digits, and non-Latin combining marks."""
    chars = []
    for ch in text:
        cat = unicodedata.category(ch)
        if cat[0] in ("L", "N", "M"):
            chars.append(ch)
        else:
            chars.append(" ")
    return " ".join("".join(chars).split())


def fold_text(text):
    """Unicode-aware casefold, special letter folding, accent & apostrophe strip."""
    if not isinstance(text, str):
        return ""
    s = unicodedata.normalize("NFKC", text)
    s = "".join(_SPECIAL_FOLD.get(ch, ch) for ch in s)
    s = _strip_latin_greek_accents(s)
    s = s.casefold()
    s = _APOSTROPHE_RE.sub("", s)
    s = s.replace("&", " and ")
    return s


def _strip_dash_edition_suffix(s):
    """Drop trailing ' - <edition/remaster/live...>' suffix if present."""
    parts = _DASH_SPLIT_RE.split(s, maxsplit=1)
    if len(parts) == 2 and parts[0].strip() and _EDITION_CUE_RE.search(parts[1]):
        return parts[0]
    return s


def normalize_title(text):
    """Normalize a song title, dropping brackets, feat., remastered, punctuation."""
    s = fold_text(text)
    if not s:
        return ""
    without_brackets = _BRACKETS_RE.sub(" ", s)
    if _alnum_words(without_brackets):
        s = without_brackets
    s = _strip_dash_edition_suffix(s)
    s = _FEAT_TAIL_RE.sub(" ", s)
    s = _REMASTER_RE.sub(" ", s)
    return _alnum_words(s)


def normalize_title_keep_brackets(text):
    """Normalize a song title while keeping text inside brackets."""
    s = fold_text(text)
    if not s:
        return ""
    s = _strip_dash_edition_suffix(s)
    s = _FEAT_TAIL_RE.sub(" ", s)
    s = _REMASTER_RE.sub(" ", s)
    return _alnum_words(s)


def _strip_leading_the(norm):
    if norm.startswith("the ") and len(norm) > 4:
        return norm[4:]
    return norm


def normalize_cache_key(artist, title):
    """Canonical lowercase Unicode-aware key for 1-hour match caching."""
    return (
        _alnum_words(fold_text(artist)),
        _alnum_words(fold_text(title)),
    )


def _strip_leading_artist_prefix(title, query_artist):
    """Strip a leading 'Surname:' / composer prefix when it matches query_artist."""
    if not isinstance(title, str) or not isinstance(query_artist, str):
        return title
    parts = _COLON_SPLIT_RE.split(title, maxsplit=1)
    if len(parts) != 2:
        return title
    prefix, rest = parts[0].strip(), parts[1].strip()
    if not prefix or not _alnum_words(fold_text(rest)):
        return title
    p_real, p_all = _artist_tokens(prefix)
    q_real, q_all = _artist_tokens(query_artist)
    if not p_all or not q_all:
        return title
    if p_real and q_real:
        if len(p_real) <= 4:
            p_set = set(p_real)
            q_set = set(q_real)
            if p_set <= q_set or q_set <= p_set:
                return rest
        if "".join(p_all) == "".join(q_all):
            return rest
    elif p_all == q_all:
        return rest
    return title


def _titles_match_core(query_title, cand_title):
    q_core = normalize_title(query_title)
    c_core = normalize_title(cand_title)
    if not q_core or not c_core:
        return False, 0
    if q_core == c_core:
        return True, 100

    q_flat = normalize_title_keep_brackets(query_title)
    c_flat = normalize_title_keep_brackets(cand_title)
    if q_flat == c_flat or q_core == c_flat or q_flat == c_core:
        return True, 95

    if _strip_leading_the(q_core) == _strip_leading_the(c_core):
        return True, 90
    if _strip_leading_the(q_flat) == _strip_leading_the(c_flat):
        return True, 85

    return False, 0


def titles_match(query_title, cand_title, query_artist=None):
    """Return (matched: bool, quality: int) comparing two song titles."""
    ok, qual = _titles_match_core(query_title, cand_title)
    if ok:
        return True, qual
    if query_artist:
        c_stripped = _strip_leading_artist_prefix(cand_title, query_artist)
        q_stripped = _strip_leading_artist_prefix(query_title, query_artist)
        if c_stripped != cand_title or q_stripped != query_title:
            ok2, qual2 = _titles_match_core(q_stripped, c_stripped)
            if ok2:
                return True, max(1, qual2 - 2)
    return False, 0


def _artist_tokens(text):
    s = fold_text(text)
    if not s:
        return [], []
    without_brackets = _BRACKETS_RE.sub(" ", s)
    if _alnum_words(without_brackets):
        s = without_brackets
    s = _FEAT_TAIL_RE.sub(" ", s)
    all_words = _alnum_words(s).split()
    real_words = [w for w in all_words if w not in ARTIST_STOPWORDS and len(w) >= 2]
    if not real_words:
        real_words = [w for w in all_words if w not in ARTIST_STOPWORDS]
    return real_words, all_words


def artists_match(query_artist, cand_artist):
    """Return (matched: bool, score: int).

    Requires sharing at least one real word, ignoring stopwords like
    'the', 'trio', 'quartet', 'orchestra', etc.
    """
    q_real, q_all = _artist_tokens(query_artist)
    c_real, c_all = _artist_tokens(cand_artist)
    if not q_all or not c_all:
        return False, 0

    if q_real and c_real:
        q_set = set(q_real)
        c_set = set(c_real)
        shared = q_set & c_set
        if shared:
            score = int(100 * len(shared) / len(q_set))
            if q_set == c_set:
                score += 10
            return True, score
        # Non-Latin names written with vs without spaces (e.g. CJK)
        q_joined = "".join(q_all)
        c_joined = "".join(c_all)
        if any(ord(ch) > 127 for ch in q_joined) and q_joined == c_joined:
            return True, 100
        return False, 0

    # Fallback only when an artist consists solely of stopwords (e.g. "The Band")
    if q_all == c_all:
        return True, 100
    return False, 0


def _extract_version_tags(text):
    s = fold_text(text)
    if not s:
        return set()
    return set(_VERSION_TAG_RE.findall(_alnum_words(s)))


def _tag_adjustment(asked_tags, cand_title, cand_album):
    cand_tags = _extract_version_tags(
        "%s %s" % (cand_title or "", cand_album or "")
    )
    score = 0
    for tag in cand_tags - asked_tags:
        if tag == "live":
            score -= 50
        else:
            score -= 80
    for tag in cand_tags & asked_tags:
        score += 20
    return score


def _is_tiny_promo_cut(dur, max_normal_dur):
    """True when dur is an obviously short promo/teaser cut compared to a
    normal-length match."""
    if dur < PROMO_CUT_ALWAYS_UNDER:
        return True
    if dur < NORMAL_MIN_DURATION and dur * 2 <= max_normal_dur:
        return True
    return False


def match_track(query_artist, query_title, candidates):
    """Pick the best matching track dict from extracted candidates, or None."""
    if not isinstance(query_artist, str) or not isinstance(query_title, str):
        return None
    if not query_artist.strip() or not query_title.strip():
        return None
    if not isinstance(candidates, list):
        return None

    asked_tags = _extract_version_tags("%s %s" % (query_title, query_artist))
    matches = []

    for idx, cand in enumerate(candidates):
        if not isinstance(cand, dict):
            continue
        if not cand.get("playable", True):
            continue
        dur = cand.get("duration")
        if isinstance(dur, bool) or not isinstance(dur, int):
            continue
        if dur < MIN_TRACK_DURATION or dur > MAX_TRACK_DURATION:
            continue

        t_ok, t_qual = titles_match(
            query_title, cand.get("title") or "", query_artist=query_artist
        )
        if not t_ok:
            continue
        a_ok, a_score = artists_match(query_artist, cand.get("artist") or "")
        if not a_ok:
            continue

        tag_adj = _tag_adjustment(
            asked_tags, cand.get("title") or "", cand.get("album") or ""
        )
        matches.append((cand, tag_adj, t_qual, a_score, idx, dur))

    if not matches:
        return None

    normal_durs = [
        dur for (_, tag_adj, _, _, _, dur) in matches
        if dur >= NORMAL_MIN_DURATION and tag_adj >= -50
    ]
    if normal_durs:
        max_normal = max(normal_durs)
        filtered = [
            m for m in matches if not _is_tiny_promo_cut(m[5], max_normal)
        ]
        if filtered:
            matches = filtered

    best_track = None
    best_key = None
    for cand, tag_adj, t_qual, a_score, idx, _dur in matches:
        key = (tag_adj, t_qual, a_score, -idx)
        if best_key is None or key > best_key:
            best_key = key
            best_track = cand

    return best_track

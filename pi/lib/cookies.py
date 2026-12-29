# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Read, filter and rewrite Netscape-format cookies.txt files.

Standard library only.  Used by g4-install-cookies (install-time filtering)
and g4-probe (build login headers in memory).

Security rules:
- Only youtube.com cookies are kept; google.com and others are dropped.
- Cookie values must never be logged or printed.  The repr of a Cookie
  shows only the name and domain, never the value.
"""

import hashlib
import os
import re

_HEADER_MARKERS = ("Netscape HTTP Cookie File", "HTTP Cookie File")
_EXPIRY_RE = re.compile(r"^-?[0-9]+(\.[0-9]+)?$")
_HTTSONLY_PREFIX = "#HttpOnly_"

YOUTUBE_DOMAIN = "youtube.com"
APISID_COOKIE = "__Secure-3PAPISID"
LOGIN_COOKIE = "LOGIN_INFO"


class CookieFileError(ValueError):
    """Raised when a cookies.txt file cannot be parsed or is not acceptable."""


class Cookie(object):
    """One cookie.  `value` holds the secret; `repr` never shows it."""

    __slots__ = ("domain", "include_subdomains", "path", "secure",
                 "expires", "name", "value", "http_only")

    def __init__(self, domain, include_subdomains, path, secure, expires,
                 name, value, http_only=False):
        self.domain = domain
        self.include_subdomains = include_subdomains
        self.path = path
        self.secure = secure
        self.expires = expires
        self.name = name
        self.value = value
        self.http_only = http_only

    def __repr__(self):
        return "<Cookie name=%r domain=%s (value hidden)>" % (
            self.name, self.domain)


def parse(text, require_header=True):
    """Parse a Netscape cookies.txt export into a list of Cookie objects.

    Lines look like:
        domain \t includeSubdomains \t path \t secure \t expiry \t name \t value
    The first line is normally a comment containing "HTTP Cookie File".
    "#HttpOnly_"-prefixed lines are real cookies (Firefox exports them).
    """
    if not isinstance(text, str):
        raise CookieFileError("cookie file is not text")
    saw_header = False
    cookies = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.rstrip("\r")
        stripped = line.strip()
        if not stripped:
            continue
        http_only = line.startswith(_HTTSONLY_PREFIX)
        if http_only:
            line = line[len(_HTTSONLY_PREFIX):]
        elif line.startswith("#"):
            if not saw_header and any(marker in line for marker in
                                      _HEADER_MARKERS):
                saw_header = True
            continue
        fields = line.split("\t")
        if len(fields) != 7:
            raise CookieFileError(
                "line %d: expected 7 tab-separated fields, found %d"
                % (lineno, len(fields)))
        domain, include_sub, path, secure, expires, name, value = fields
        if not domain or not name:
            raise CookieFileError("line %d: empty domain or name" % lineno)
        if expires and not _EXPIRY_RE.match(expires):
            raise CookieFileError("line %d: expiry is not a number" % lineno)
        cookies.append(Cookie(
            domain=domain,
            include_subdomains=(include_sub.strip().upper() == "TRUE"),
            path=path,
            secure=(secure.strip().upper() == "TRUE"),
            expires=expires,
            name=name,
            value=value,
            http_only=http_only,
        ))
    if require_header and not saw_header:
        raise CookieFileError(
            "this does not look like a Netscape cookies.txt export "
            '(no "HTTP Cookie File" header line)')
    return cookies


def is_youtube_domain(domain):
    """True for youtube.com and any of its subdomains, nothing else."""
    d = (domain or "").lstrip(".").lower()
    return d == YOUTUBE_DOMAIN or d.endswith("." + YOUTUBE_DOMAIN)


def filter_youtube(cookies):
    """Keep only youtube.com cookies, in order."""
    return [c for c in cookies if is_youtube_domain(c.domain)]


def find(cookies, name):
    """The first cookie with this name, or None."""
    for c in cookies:
        if c.name == name:
            return c
    return None


def has_apisid(cookies):
    """True if the cookie ytmusicapi signs requests with is present."""
    c = find(cookies, APISID_COOKIE)
    return c is not None and bool(c.value)


def has_login(cookies):
    """True if both __Secure-3PAPISID and LOGIN_INFO are present and non-empty.

    When YouTube ends a session, yt-dlp removes LOGIN_INFO when rewriting
    the cookie file.
    """
    login = find(cookies, LOGIN_COOKIE)
    return has_apisid(cookies) and login is not None and bool(login.value)


def file_token(path):
    """Lightweight stat token to notice a newly installed cookie file."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_ino, st.st_size, st.st_mtime_ns)


def file_fingerprint(path):
    """Stat + SHA-256 fingerprint of a cookie file before copying."""
    st = os.stat(path)
    with open(path, "rb") as f:
        data = f.read()
    digest = hashlib.sha256(data).hexdigest()
    return (st.st_ino, st.st_size, st.st_mtime_ns, digest)


def apisid_fingerprint(path):
    """Return SHA-256 of __Secure-3PAPISID in `path`, or None if unavailable.

    Used by ytdata to distinguish routine cookie rotation by g4-fetch (same
    session) from a newly installed login/account (different session) without
    ever storing or logging the raw cookie value.
    """
    try:
        with open(path, "r", encoding="utf-8", errors="strict") as f:
            text = f.read()
        parsed = filter_youtube(parse(text, require_header=False))
    except (OSError, UnicodeDecodeError, CookieFileError):
        return None
    apisid = find(parsed, APISID_COOKIE)
    if apisid is None or not apisid.value:
        return None
    return hashlib.sha256(apisid.value.encode("utf-8")).hexdigest()


_COPY_PID_RE = re.compile(r"\Acookies\.(\d+)\.txt\Z")


def cleanup_stale_copies(work_dir, exclude_path=None, force=False):
    """Remove leftover cookies.*.txt copies in work_dir (e.g. after SIGKILL).

    When force=False, only removes copies whose owning PID no longer exists.
    When force=True (caller holds FetchLock), removes all copies except
    exclude_path.
    """
    removed = []
    if not work_dir or not os.path.isdir(work_dir):
        return removed
    exclude_abs = os.path.abspath(exclude_path) if exclude_path else None
    try:
        names = os.listdir(work_dir)
    except OSError:
        return removed
    for name in names:
        if not (name.startswith("cookies.") and name.endswith(".txt")):
            continue
        full = os.path.join(work_dir, name)
        if exclude_abs and os.path.abspath(full) == exclude_abs:
            continue
        if not force:
            m = _COPY_PID_RE.match(name)
            if not m:
                continue
            pid = int(m.group(1))
            try:
                os.kill(pid, 0)
                continue  # process is still alive
            except ProcessLookupError:
                pass      # process is gone -> stale copy
            except PermissionError:
                continue  # alive under another user
            except OSError:
                continue
        try:
            os.unlink(full)
            removed.append(full)
        except OSError:
            pass
    return removed


def _cookie_tuples(cookie_list):
    return [
        (c.domain, c.include_subdomains, c.path, c.secure,
         c.expires, c.name, c.value, c.http_only)
        for c in cookie_list
    ]


def prepare_cookie_copy(orig_path, work_dir, name="cookies.work.txt"):
    """Copy orig_path into work_dir (mode 0600) and return (copy_path, fp).

    yt-dlp writes to the copy instead of the real cookie file so an
    interrupted run or a dropped session cannot corrupt the login
    the real cookie file is only replaced when login cookies are still present.
    """
    os.makedirs(work_dir, exist_ok=True)
    fp = file_fingerprint(orig_path)
    with open(orig_path, "rb") as f:
        data = f.read()
    copy_path = os.path.join(work_dir, name)
    try:
        os.unlink(copy_path)
    except FileNotFoundError:
        pass
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(copy_path, flags, 0o600)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
            out.flush()
    except BaseException:
        try:
            os.unlink(copy_path)
        except OSError:
            pass
        raise
    os.chmod(copy_path, 0o600)
    return copy_path, fp


def _filter_raw_lines(text):
    """Keep header/comment lines and youtube.com cookie lines, preserving
    #HttpOnly_ prefixes written by yt-dlp."""
    out = []
    for raw in text.splitlines():
        line = raw.rstrip("\r")
        stripped = line.strip()
        if not stripped:
            continue
        if line.startswith(_HTTSONLY_PREFIX):
            body = line[len(_HTTSONLY_PREFIX):]
            fields = body.split("\t")
            if len(fields) == 7 and is_youtube_domain(fields[0]):
                out.append(line)
        elif line.startswith("#"):
            out.append(line)
        else:
            fields = line.split("\t")
            if len(fields) == 7 and is_youtube_domain(fields[0]):
                out.append(line)
    return "\n".join(out) + "\n"


def commit_cookie_copy(orig_path, copy_path, orig_fp):
    """Atomically replace orig_path with copy_path if safe.

    Refuses to replace orig_path when:
    - copy_path cannot be parsed or no longer has a valid login
      (returns "login_lost"),
    - copy_path content is identical to orig_fp (returns "unchanged"),
    - orig_path disappeared or changed since orig_fp was taken, e.g.
      the user installed a fresh cookie file during the fetch
      (returns "orig_changed").

    On replacement, writes a 0600 temp file beside orig_path, fsyncs it,
    and renames it into place with os.replace (returns "replaced").
    """
    try:
        with open(copy_path, "r", encoding="utf-8", errors="strict") as f:
            copy_text = f.read()
    except (OSError, UnicodeDecodeError):
        return "login_lost"

    try:
        parsed = parse(copy_text, require_header=False)
    except CookieFileError:
        return "login_lost"

    kept = filter_youtube(parsed)
    if not has_login(kept):
        return "login_lost"

    filtered_bytes = _filter_raw_lines(copy_text).encode("utf-8")
    new_digest = hashlib.sha256(filtered_bytes).hexdigest()
    if new_digest == orig_fp[3]:
        return "unchanged"

    try:
        cur_fp = file_fingerprint(orig_path)
    except OSError:
        return "orig_changed"
    if cur_fp != orig_fp:
        return "orig_changed"

    # If yt-dlp only rewrote comment headers without changing any actual
    # youtube.com cookie, leave the original file untouched.
    try:
        with open(orig_path, "r", encoding="utf-8", errors="strict") as f:
            orig_parsed = filter_youtube(parse(f.read(), require_header=False))
        if _cookie_tuples(orig_parsed) == _cookie_tuples(kept):
            return "unchanged"
    except (OSError, UnicodeDecodeError, CookieFileError):
        pass

    tmp_path = "%s.tmp.%d" % (orig_path, os.getpid())
    try:
        os.unlink(tmp_path)
    except FileNotFoundError:
        pass
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(tmp_path, flags, 0o600)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(filtered_bytes)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(tmp_path, 0o600)
        # Re-check immediately before atomic replace to narrow the window.
        try:
            if file_fingerprint(orig_path) != orig_fp:
                os.unlink(tmp_path)
                return "orig_changed"
        except OSError:
            os.unlink(tmp_path)
            return "orig_changed"
        os.replace(tmp_path, orig_path)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise
    return "replaced"


def render(cookies):
    """Write cookies back out as a Netscape cookies.txt file."""
    lines = ["# Netscape HTTP Cookie File",
             "# (filtered by g4music: youtube.com cookies only)"]
    for c in cookies:
        lines.append("\t".join((
            c.domain,
            "TRUE" if c.include_subdomains else "FALSE",
            c.path or "/",
            "TRUE" if c.secure else "FALSE",
            c.expires or "0",
            c.name,
            c.value,
        )))
    return "\n".join(lines) + "\n"


def cookie_header(cookies):
    """A Cookie: header value for all given cookies (used by g4-probe)."""
    return "; ".join("%s=%s" % (c.name, c.value) for c in cookies)

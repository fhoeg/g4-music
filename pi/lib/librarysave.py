# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Protected single writing call: create a private YouTube Music playlist.

Security & safety guarantees:
- Always creates with privacy_status="PRIVATE" (fixed in code).
- Never calls edit_playlist, delete_playlist, add_playlist_items, or rate_*.
- Rejects unknown fields, invalid/duplicate video IDs, '<'/'>'/control chars.
- Verifies live signed-in account name matches the dialog account right before
  writing.
- Verifies the client's onBehalfOfUser equals the configured brand_account
  (prevents open_client's TypeError fallback from silently writing to the wrong
  account).
- Persists request_id as "pending" atomically on disk BEFORE writing, and
  persists rate-limit timestamps (5/hour, 10/day) on disk. Repeating the same
  request_id never writes a second time, even after a crash or restart.
- Never retries automatically. Timeouts and broken responses return
  save_unknown (502); gated errors return save_refused (409).
- Logs only result status and song counts (never titles, song names, or
  account names).
"""

import json
import math
import os
import re
import threading
import time

import ids
import ytdata

MAX_TITLE_CHARS = 100
MAX_TRACK_IDS = 100
MAX_ACCOUNT_CHARS = 120
MAX_SAVES_PER_HOUR = 5
MAX_SAVES_PER_DAY = 10
MAX_STORED_REQUESTS = 200

_REQUEST_ID_RE = re.compile(r"\A[A-Za-z0-9_-]{8,64}\Z")

SAVE_UNKNOWN_MESSAGE = (
    "YouTube did not confirm. Check your playlists before saving again."
)
SAVE_GATED_MESSAGE = (
    "YouTube requires answering a prompt in a web browser before creating a "
    "playlist. Nothing was created."
)
SAVE_STATE_DAMAGED_MESSAGE = (
    "Playlist save state file on the Pi is damaged and was kept aside. "
    "Saving is disabled until it is checked."
)
ALLOWED_FORM_KEYS = frozenset(("title", "ids", "account", "request_id"))
_VALID_STORED_STATUSES = frozenset(("pending", "ok", "refused", "unknown"))


def get_client_brand_account(client):
    """Inspect ytmusicapi client context for active onBehalfOfUser value."""
    ctx = getattr(client, "context", None)
    if isinstance(ctx, dict):
        inner = ctx.get("context")
        if isinstance(inner, dict):
            user = inner.get("user")
            if isinstance(user, dict):
                val = user.get("onBehalfOfUser")
                if isinstance(val, str):
                    return val.strip()
    return ""


def _is_gated_exception(exc):
    cls_names = " ".join(c.__name__.lower() for c in type(exc).__mro__)
    if "gated" in cls_names:
        return True
    return False


def validate_create_params(form):
    """Validate POST /api/library/create form dict strictly.

    Returns (title, video_ids, account, request_id) or raises YtDataError.
    """
    if not isinstance(form, dict):
        raise ytdata.YtDataError("bad_request", "Invalid request body.")

    keys = set(form.keys())
    unknown = keys - ALLOWED_FORM_KEYS
    if unknown:
        raise ytdata.YtDataError("bad_request", "Unknown parameter in request.")
    missing = ALLOWED_FORM_KEYS - keys
    if missing:
        raise ytdata.YtDataError("bad_request", "Missing required parameter.")

    def _one(name):
        vals = form.get(name)
        if isinstance(vals, list):
            if len(vals) != 1:
                raise ytdata.YtDataError("bad_request", "Duplicate parameter.")
            return vals[0]
        return vals

    raw_title = _one("title")
    if not isinstance(raw_title, str) or ids.has_control_chars(raw_title):
        raise ytdata.YtDataError("bad_request", "Invalid playlist title.")
    if "<" in raw_title or ">" in raw_title:
        raise ytdata.YtDataError(
            "bad_request", "Playlist title must not contain < or >."
        )
    title = raw_title.strip()
    if not title or len(title) > MAX_TITLE_CHARS:
        raise ytdata.YtDataError(
            "bad_request",
            "Playlist title must be 1 to %d characters." % MAX_TITLE_CHARS,
        )

    raw_ids = _one("ids")
    if not isinstance(raw_ids, str) or not raw_ids.strip():
        raise ytdata.YtDataError("bad_request", "At least one video ID is required.")
    parts = raw_ids.split(",")
    if len(parts) < 1 or len(parts) > MAX_TRACK_IDS:
        raise ytdata.YtDataError(
            "bad_request",
            "Playlist must contain 1 to %d songs." % MAX_TRACK_IDS,
        )
    video_ids = []
    seen = set()
    for part in parts:
        if not ids.is_video_id(part):
            raise ytdata.YtDataError("bad_request", "Invalid video ID in ids list.")
        if part in seen:
            raise ytdata.YtDataError("bad_request", "Duplicate video ID in ids list.")
        seen.add(part)
        video_ids.append(part)

    raw_account = _one("account")
    if not isinstance(raw_account, str) or ids.has_control_chars(raw_account):
        raise ytdata.YtDataError("bad_request", "Invalid account name.")
    account = raw_account.strip()
    if not account or len(account) > MAX_ACCOUNT_CHARS:
        raise ytdata.YtDataError("bad_request", "Invalid account name.")

    raw_req_id = _one("request_id")
    if not isinstance(raw_req_id, str) or not _REQUEST_ID_RE.match(raw_req_id):
        raise ytdata.YtDataError("bad_request", "Invalid request_id.")

    return title, video_ids, account, raw_req_id


class LibrarySaveService(object):
    """Disk-backed idempotency, rate limiting, and guarded playlist creation."""

    def __init__(self, data_service, state_path=None, enabled=True,
                 max_per_hour=MAX_SAVES_PER_HOUR,
                 max_per_day=MAX_SAVES_PER_DAY,
                 clock=None, log_fn=None):
        self.data = data_service
        self.state_path = state_path
        self.enabled = bool(enabled)
        self.max_per_hour = int(max_per_hour)
        self.max_per_day = int(max_per_day)
        self._clock = clock or time.time
        self._log = log_fn or (lambda msg: None)

        self._lock = threading.Lock()
        self._timestamps = []
        self._requests = {}
        self.state_damaged = False
        self.damaged_backup_path = None
        self._load_state()

    def _keep_damaged_state_aside(self):
        """Move a damaged state file aside without overwriting existing backups."""
        if not self.state_path or not os.path.exists(self.state_path):
            return False
        base = self.state_path + ".damaged"
        dest = base
        suffix = 1
        while os.path.exists(dest) and suffix < 1000:
            suffix += 1
            dest = "%s-%d" % (base, suffix)
        if os.path.exists(dest):
            return False
        try:
            os.rename(self.state_path, dest)
            self.damaged_backup_path = dest
            return True
        except OSError:
            return False

    def _mark_state_damaged(self):
        self.state_damaged = True
        self._timestamps = []
        self._requests = {}
        moved = self._keep_damaged_state_aside()
        self._log("library_save state_damaged kept_aside=%s" % ("yes" if moved else "no"))

    def _load_state(self):
        if not self.state_path or not os.path.exists(self.state_path):
            return
        if not os.path.isfile(self.state_path):
            self._mark_state_damaged()
            return
        try:
            with open(self.state_path, "r", encoding="utf-8") as fh:
                raw = json.load(fh)
        except (OSError, ValueError):
            self._mark_state_damaged()
            return
        if not isinstance(raw, dict):
            self._mark_state_damaged()
            return

        ts_list = raw.get("timestamps")
        reqs = raw.get("requests")
        if not isinstance(ts_list, list) or not isinstance(reqs, dict):
            self._mark_state_damaged()
            return

        parsed_ts = []
        for x in ts_list:
            if isinstance(x, bool) or not isinstance(x, (int, float)):
                self._mark_state_damaged()
                return
            fx = float(x)
            if not math.isfinite(fx):
                self._mark_state_damaged()
                return
            parsed_ts.append(fx)

        parsed_reqs = {}
        for k, v in reqs.items():
            if not isinstance(k, str) or not k or not isinstance(v, dict):
                self._mark_state_damaged()
                return
            st = v.get("status")
            if not isinstance(st, str) or st not in _VALID_STORED_STATUSES:
                self._mark_state_damaged()
                return
            if st == "ok":
                pid = v.get("playlist_id")
                if not isinstance(pid, str) or not ids.is_playlist_id(pid):
                    self._mark_state_damaged()
                    return
            parsed_reqs[k] = dict(v)

        self._timestamps = parsed_ts
        self._requests = parsed_reqs

    def _save_state_locked(self):
        if self.state_damaged:
            raise ytdata.YtDataError("save_refused", SAVE_STATE_DAMAGED_MESSAGE)
        if not self.state_path:
            return
        # Keep stored requests bounded by creation time.
        if len(self._requests) > MAX_STORED_REQUESTS:
            ordered = sorted(
                self._requests.items(),
                key=lambda kv: float(kv[1].get("created_at", 0.0)),
            )
            self._requests = dict(ordered[-MAX_STORED_REQUESTS:])
        payload = {
            "timestamps": list(self._timestamps),
            "requests": self._requests,
        }
        parent = os.path.dirname(self.state_path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        tmp = "%s.tmp.%d" % (self.state_path, os.getpid())
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, sort_keys=True)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, self.state_path)

    def _result_from_stored(self, rec):
        status = rec.get("status")
        if status == "ok":
            return {
                "ok": True,
                "id": rec["playlist_id"],
                "saved_count": int(rec.get("saved_count", rec.get("requested_count", 0))),
                "requested_count": int(rec.get("requested_count", 0)),
                "verified": bool(rec.get("verified", False)),
            }
        if status == "refused":
            code = rec.get("code") or "save_refused"
            msg = rec.get("message") or ytdata.DEFAULT_ERROR_MESSAGES["save_refused"]
            raise ytdata.YtDataError(code, msg)
        # Both "unknown" and leftover "pending" (crash/restart mid-write) must
        # never trigger a second write.
        raise ytdata.YtDataError("save_unknown", SAVE_UNKNOWN_MESSAGE)

    def _check_limits_locked(self, now):
        day_cutoff = now - 86400.0
        hour_cutoff = now - 3600.0
        self._timestamps = [t for t in self._timestamps if t > day_cutoff]
        in_hour = sum(1 for t in self._timestamps if t > hour_cutoff)
        if in_hour >= self.max_per_hour:
            raise ytdata.YtDataError(
                "save_refused",
                "Playlist save limit reached (%d per hour). Try again later."
                % self.max_per_hour,
            )
        if len(self._timestamps) >= self.max_per_day:
            raise ytdata.YtDataError(
                "save_refused",
                "Playlist save limit reached (%d per day). Try again later."
                % self.max_per_day,
            )

    def _check_brand_account(self, client):
        expected = (getattr(self.data, "brand_account", "") or "").strip()
        actual = get_client_brand_account(client)
        if actual != expected:
            if expected:
                raise ytdata.YtDataError(
                    "save_refused",
                    "Brand account is not active on the YouTube Music client; "
                    "nothing was created.",
                )
            raise ytdata.YtDataError(
                "save_refused",
                "Unexpected brand account on the YouTube Music client; "
                "nothing was created.",
            )

    def create_playlist(self, title, video_ids, account, request_id):
        """Create a PRIVATE playlist on YouTube Music with full safety checks."""
        # 0. Refuse if disk state was damaged (never silently reset limits/idempotency).
        if self.state_damaged:
            self._log("library_create result=refused reason=state_damaged")
            raise ytdata.YtDataError("save_refused", SAVE_STATE_DAMAGED_MESSAGE)

        # 1. Idempotency check FIRST (never writes twice for same request_id).
        with self._lock:
            existing = self._requests.get(request_id)
            if existing is not None:
                self._log("library_create replay status=%s" % existing.get("status", "?"))
                return self._result_from_stored(existing)

        # 2. Config & signed-in & global pause checks.
        if not self.enabled:
            self._log("library_create result=refused reason=disabled")
            raise ytdata.YtDataError(
                "save_refused",
                "Saving playlists to YouTube Music is turned off on the Pi.",
            )
        if getattr(self.data, "allow_signed_out", False):
            self._log("library_create result=refused reason=signed_out")
            raise ytdata.YtDataError(
                "save_refused",
                "Saving playlists requires a YouTube Music login.",
            )
        pause_check = getattr(self.data, "_pause_check", None)
        if pause_check is not None:
            until_wall = pause_check()
            if until_wall is not None:
                self._log("library_create result=refused reason=paused")
                raise ytdata.YtDataError(
                    "paused", ytdata.format_paused_message(until_wall)
                )

        # 3. Serialize with all ytmusicapi calls on data_service._api_lock.
        with self.data._api_lock:
            # Re-check idempotency, pause, and disk limits under lock.
            now = self._clock()
            with self._lock:
                existing = self._requests.get(request_id)
                if existing is not None:
                    self._log("library_create replay status=%s" % existing.get("status", "?"))
                    return self._result_from_stored(existing)
                if pause_check is not None:
                    until_wall = pause_check()
                    if until_wall is not None:
                        self._log("library_create result=refused reason=paused")
                        raise ytdata.YtDataError(
                            "paused", ytdata.format_paused_message(until_wall)
                        )
                self._check_limits_locked(now)

            # Open authenticated client and verify brand account + live account name.
            client = self.data._get_auth_client_locked()
            self._check_brand_account(client)
            live_account = self.data._verify_account_locked(client)
            if live_account != account:
                self._log("library_create result=refused reason=account_mismatch")
                raise ytdata.YtDataError(
                    "save_refused",
                    "The signed-in YouTube Music account does not match; "
                    "nothing was created.",
                )

            # Persist "pending" + rate-limit timestamp BEFORE calling YouTube so a
            # crash or restart mid-write can never cause a duplicate write.
            with self._lock:
                self._timestamps.append(now)
                self._requests[request_id] = {
                    "status": "pending",
                    "created_at": now,
                    "requested_count": len(video_ids),
                }
                self._save_state_locked()

            # Single write call: PRIVATE is hardcoded.
            try:
                raw_pid = client.create_playlist(
                    title,
                    "",
                    privacy_status="PRIVATE",
                    video_ids=list(video_ids),
                )
            except Exception as exc:
                if _is_gated_exception(exc):
                    with self._lock:
                        self._requests[request_id] = {
                            "status": "refused",
                            "created_at": now,
                            "requested_count": len(video_ids),
                            "code": "save_refused",
                            "message": SAVE_GATED_MESSAGE,
                        }
                        self._save_state_locked()
                    self._log("library_create result=refused reason=gated")
                    raise ytdata.YtDataError("save_refused", SAVE_GATED_MESSAGE)

                err = ytdata.classify_exception(exc)
                if err.code == "paused":
                    paused_err = self.data._handle_rate_limit(err)
                    with self._lock:
                        self._requests[request_id] = {
                            "status": "refused",
                            "created_at": now,
                            "requested_count": len(video_ids),
                            "code": "paused",
                            "message": paused_err.message,
                        }
                        self._save_state_locked()
                    self._log("library_create result=refused reason=rate_limited")
                    raise paused_err

                # Timeout, connection error, or unexpected error after sending:
                # write status is uncertain -> save_unknown, never retry!
                with self._lock:
                    self._requests[request_id] = {
                        "status": "unknown",
                        "created_at": now,
                        "requested_count": len(video_ids),
                        "code": "save_unknown",
                        "message": SAVE_UNKNOWN_MESSAGE,
                    }
                    self._save_state_locked()
                self._log("library_create result=unknown")
                raise ytdata.YtDataError("save_unknown", SAVE_UNKNOWN_MESSAGE)

            if not isinstance(raw_pid, str) or not ids.is_playlist_id(raw_pid):
                with self._lock:
                    self._requests[request_id] = {
                        "status": "unknown",
                        "created_at": now,
                        "requested_count": len(video_ids),
                        "code": "save_unknown",
                        "message": SAVE_UNKNOWN_MESSAGE,
                    }
                    self._save_state_locked()
                self._log("library_create result=unknown reason=bad_response")
                raise ytdata.YtDataError("save_unknown", SAVE_UNKNOWN_MESSAGE)

            # Invalidate playlists cache so the next reload shows the new playlist.
            with self.data._state_lock:
                self.data._playlists_cache = None

            # Read back once to count the songs; if this read fails, the save
            # still counts as successful.
            saved_count = len(video_ids)
            verified = False
            try:
                raw_pl = client.get_playlist(raw_pid, limit=200)
                if isinstance(raw_pl, dict) and isinstance(raw_pl.get("tracks"), list):
                    extracted = ytdata.extract_playlist(raw_pl, raw_pid, limit=200)
                    saved_count = len(extracted["tracks"])
                    verified = True
            except Exception:
                pass

            rec = {
                "status": "ok",
                "created_at": now,
                "playlist_id": raw_pid,
                "saved_count": saved_count,
                "requested_count": len(video_ids),
                "verified": verified,
            }
            with self._lock:
                self._requests[request_id] = rec
                self._save_state_locked()
            self._log(
                "library_create result=ok requested=%d saved=%d"
                % (len(video_ids), saved_count)
            )
            return self._result_from_stored(rec)

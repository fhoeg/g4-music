# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Single-worker fetch queue with prefetching, debounce, and safety stops.

Standard library only.  Rules:
- At most ONE song fetch runs at a time.
- Wishes: primary song A plus the first `prefetch` (default 2) of `next`.
- Each prepare() replaces the previous wishes.
- If the currently fetching song is no longer wanted, or is a background
  prefetch blocking an uncached primary song, it is stopped.
- New wishes wait `debounce_seconds` (1.5 s) before starting a fetch, so
  quick skipping does not flood YouTube.
- Safety stop: at most `max_fetches_per_hour` (40) and `max_fetches_per_day`
  (200), no automatic retries, and a 1-hour pause after "rate-limited" or
  "not a bot".  After a pause, safety stop, offline, youtube_changed,
  login_required, or disk_full error, the wish list is cleared so nothing
  prefetches or retries on its own without a new client request.
- Pause deadline and hourly/daily fetch counters can be persisted across
  restarts via `state_path`.
- A fetch taking over `fetch_timeout_seconds` (10 min) is stopped.
- Login lost check: after any fetch yielding itag 140 or failing for an
  unclear reason, checks the login; if gone, discards the 140 file and
  reports login_required until a new cookie file is installed.
"""

import errno
import json
import os
import signal
import subprocess
import threading
import time

import fetchcmd
import ids
import layout
import ytdata

# Errors after which prefetching stops and wishes are cleared until a new
# client request arrives (keeps single-track not_available from blocking
# prefetch of the next song in a playlist).
_STOP_PREFETCH_ERRORS = frozenset({
    "offline",
    "youtube_changed",
    "paused",
    "login_required",
    "disk_full",
})


class SubprocessHandle(object):
    """Wraps a g4-fetch subprocess started in its own process group."""

    def __init__(self, proc):
        self._proc = proc

    def poll(self):
        return self._proc.poll()

    @property
    def returncode(self):
        return self._proc.returncode

    def terminate(self):
        if self._proc.poll() is not None:
            return
        try:
            os.killpg(self._proc.pid, signal.SIGTERM)
        except OSError:
            try:
                self._proc.terminate()
            except OSError:
                pass

    def kill(self):
        if self._proc.poll() is not None:
            return
        try:
            os.killpg(self._proc.pid, signal.SIGKILL)
        except OSError:
            try:
                self._proc.kill()
            except OSError:
                pass

    def wait(self, timeout=None):
        try:
            return self._proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            return None


class SubprocessFetchRunner(object):
    """Runs pi/bin/g4-fetch as a separate process."""

    def __init__(self, fetch_bin=None, allow_signed_out=False,
                 wait_lock=True, env=None):
        self.fetch_bin = fetch_bin or layout.FETCH_BIN
        self.allow_signed_out = bool(allow_signed_out)
        self.wait_lock = bool(wait_lock)
        self.env = env

    def build_cmd(self, video_id):
        if not ids.is_video_id(video_id):
            raise ids.VideoIdError("invalid video ID")
        cmd = [self.fetch_bin]
        if self.allow_signed_out:
            cmd.append("--allow-signed-out")
        if self.wait_lock:
            cmd.append("--wait")
        cmd.extend(["--", video_id])
        return cmd

    def start(self, video_id):
        cmd = self.build_cmd(video_id)
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            env=self.env,
        )
        return SubprocessHandle(proc)


class FetchQueue(object):
    """Manage song or video wishes, prefetching, rate limits, and a single worker."""

    def __init__(self, cache, config, runner=None, login_checker=None,
                 is_login_blocked=None, mark_login_required=None,
                 cookie_token_fn=None, allow_signed_out=False,
                 error_retry_cooldown=3600.0, state_path=None,
                 clock=None, wall_clock=None, on_log=None,
                 on_rate_limited=None, other_busy_fn=None):
        self.cache = cache
        self.config = config
        self.runner = runner or SubprocessFetchRunner(
            allow_signed_out=allow_signed_out)
        self._login_checker = login_checker
        self._is_login_blocked = is_login_blocked
        self._mark_login_required = mark_login_required
        self._cookie_token_fn = cookie_token_fn
        self.allow_signed_out = bool(allow_signed_out)
        self.error_retry_cooldown = float(error_retry_cooldown)
        self.state_path = state_path
        self._clock = clock or time.monotonic
        self._wall_clock = wall_clock or time.time
        self._on_log = on_log
        self._on_rate_limited = on_rate_limited
        self._other_busy_fn = other_busy_fn

        self._lock = threading.RLock()
        self._cond = threading.Condition(self._lock)
        self._stop_flag = False
        self._thread = None

        self._wishes = []               # active ordered unique video IDs
        self._last_primary = None       # last primary requested by client
        self._debounce_until = 0.0
        self._current_id = None
        self._current_handle = None
        self._current_started_at = 0.0
        self._current_last_step_at = 0.0
        self._current_wait_credit = 0.0
        self._current_cancelled = False

        # video_id -> {"code", "message", "recorded", "retry_after"}
        self._errors = {}
        self._last_cookie_token = (
            self._cookie_token_fn() if self._cookie_token_fn else None)
        # monotonic timestamps of started fetches (for 40/h and 200/day limits)
        self._fetch_times = []
        self._paused_until_mono = 0.0
        self._paused_until_wall = 0.0

        self._load_state()

    def _log(self, msg):
        if self._on_log is not None:
            self._on_log(ids.redact_urls(msg))

    # --- persistent rate-limit & pause state ---------------------------------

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

        raw_times = data.get("fetch_times")
        if isinstance(raw_times, list):
            restored = []
            for ts in raw_times:
                if isinstance(ts, (int, float)) and not isinstance(ts, bool):
                    age = now_wall - float(ts)
                    if 0.0 <= age < 86400.0:
                        restored.append(now_mono - age)
            restored.sort()
            self._fetch_times = restored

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
        # Convert monotonic timestamps to wall-clock epoch seconds for disk.
        wall_times = []
        for t in self._fetch_times:
            age = now_mono - t
            if 0.0 <= age < 86400.0:
                wall_times.append(round(now_wall - age, 3))
        payload = {
            "fetch_times": wall_times,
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

    # --- lifecycle -----------------------------------------------------------

    def start(self):
        """Start the background worker thread."""
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return
            self._stop_flag = False
            self._thread = threading.Thread(
                target=self._run_loop, name="g4-fetch-worker", daemon=True)
            self._thread.start()

    def stop(self):
        """Stop the background worker and terminate any running fetch."""
        with self._lock:
            self._stop_flag = True
            if self._current_handle is not None:
                self._cancel_current_locked()
            self._cond.notify_all()
            thread = self._thread
        if thread is not None:
            thread.join(timeout=5.0)

    def _run_loop(self):
        while True:
            try:
                with self._lock:
                    if self._stop_flag:
                        return
                    wait_s = self._step_locked()
                    if self._stop_flag:
                        return
                    self._cond.wait(timeout=wait_s)
            except Exception as exc:
                self._log("worker error=%s" % exc.__class__.__name__)
                with self._lock:
                    if self._stop_flag:
                        return
                    self._cond.wait(timeout=1.0)

    def step(self):
        """Advance the state machine once (deterministic entry point for tests)."""
        with self._lock:
            return self._step_locked()

    def trigger_pause(self):
        """Pause fetching for `pause_seconds`, cancel any active/waiting fetch,
        and clear wishes (e.g. HTTP 429 or rate limit in the other queue)."""
        now_mono = self._clock()
        now_wall = self._wall_clock()
        with self._lock:
            pause_s = float(self.config.pause_seconds)
            self._paused_until_mono = max(
                self._paused_until_mono, now_mono + pause_s)
            self._paused_until_wall = max(
                self._paused_until_wall, now_wall + pause_s)
            msg = ytdata.format_paused_message(self._paused_until_wall)
            if self._current_handle is not None:
                vid = self._current_id
                self._cancel_current_locked()
                if vid is not None:
                    self._set_error_locked(
                        vid, "paused", msg, now_mono,
                        retry_after=self._paused_until_mono,
                    )
            self._wishes = []
            self._save_state_locked(now_mono, now_wall)
            self._cond.notify_all()
            self._log("queue paused_external")

    # --- client API ----------------------------------------------------------

    def _set_error_locked(self, video_id, code, message, now_mono,
                          retry_after=None):
        self._errors[video_id] = {
            "code": code,
            "message": message,
            "recorded": now_mono,
            "retry_after": retry_after,
        }

    def _sync_errors_locked(self, now_mono, clear_paused=False):
        """Clear login_required errors when cookies change, and (only on
        client calls, never from the worker loop) clear expired paused errors."""
        if self._cookie_token_fn is not None:
            token = self._cookie_token_fn()
            if token != self._last_cookie_token:
                self._last_cookie_token = token
                for vid in list(self._errors.keys()):
                    if self._errors[vid]["code"] == "login_required":
                        self._errors.pop(vid, None)
        if clear_paused:
            for vid in list(self._errors.keys()):
                err = self._errors[vid]
                if (err["code"] == "paused"
                        and err["retry_after"] is not None
                        and now_mono >= err["retry_after"]):
                    self._errors.pop(vid, None)

    def prepare(self, primary_id, next_ids=(), retry=False):
        """Replace wishes with [primary_id] + first `prefetch` of next_ids.

        Returns the current state dicts for all named IDs (primary + all
        validated next_ids).  A repeated call for the same failed primary_id
        will NOT retry before `error_retry_cooldown` (default 1 hour) unless
        `retry=True` is passed.
        """
        if not ids.is_video_id(primary_id):
            raise ids.VideoIdError("invalid video ID")
        validated_next = []
        for vid in next_ids:
            if not ids.is_video_id(vid):
                raise ids.VideoIdError("invalid video ID in next list")
            validated_next.append(vid)

        # Build deduplicated active wish list capped at 1 + prefetch.
        max_wishes = 1 + int(self.config.prefetch)
        new_wishes = []
        for vid in [primary_id] + validated_next:
            if vid not in new_wishes:
                new_wishes.append(vid)
            if len(new_wishes) >= max_wishes:
                break

        now_mono = self._clock()
        now_wall = self._wall_clock()

        with self._lock:
            self._sync_errors_locked(now_mono, clear_paused=True)

            # Touch any already-cached songs in the requested list.
            for vid in new_wishes:
                if self.cache.has_track(vid):
                    try:
                        self.cache.touch(vid, now=now_wall)
                    except OSError:
                        pass
                    self._errors.pop(vid, None)

            prev_wishes = self._wishes
            prev_primary = self._last_primary
            wishes_changed = (new_wishes != prev_wishes)
            self._wishes = new_wishes
            self._last_primary = primary_id

            cleared_any = False
            # Explicit retry or navigating to a different primary song clears
            # any prior error on primary_id so user clicks work immediately.
            if (retry or primary_id != prev_primary) and primary_id in self._errors:
                self._errors.pop(primary_id, None)
                cleared_any = True
            # Also clear errors older than error_retry_cooldown (default 1 h),
            # so clicking the same song again much later retries cleanly, while
            # a client repeatedly re-posting prepare cannot cause fetch storms.
            for vid in new_wishes:
                err = self._errors.get(vid)
                if (err is not None
                        and (now_mono - err["recorded"]) >= self.error_retry_cooldown):
                    self._errors.pop(vid, None)
                    cleared_any = True

            # Cancel active fetch if it is no longer wanted, OR if it is a
            # background prefetch while a different uncached song is now primary.
            if self._current_id is not None:
                primary_needs_fetch = (
                    not self.cache.has_track(primary_id)
                    and primary_id not in self._errors
                )
                unwanted = self._current_id not in new_wishes
                blocks_primary = (
                    self._current_id != primary_id and primary_needs_fetch
                )
                if unwanted or blocks_primary:
                    self._cancel_current_locked()

            if wishes_changed or cleared_any:
                first_needed = self._next_needed_locked()
                if (wishes_changed
                        and first_needed is not None
                        and first_needed != self._current_id):
                    self._debounce_until = (
                        now_mono + float(self.config.debounce_seconds))
                self._cond.notify_all()

            all_named = [primary_id] + validated_next
            return [self._track_state_locked(vid, now_mono, now_wall)
                    for vid in all_named]

    def get_track_state(self, video_id):
        """Return the state dict for one video ID."""
        if not ids.is_video_id(video_id):
            raise ids.VideoIdError("invalid video ID")
        now_mono = self._clock()
        now_wall = self._wall_clock()
        with self._lock:
            self._sync_errors_locked(now_mono, clear_paused=True)
            if self.cache.has_track(video_id):
                try:
                    self.cache.touch(video_id, now=now_wall)
                except OSError:
                    pass
                self._errors.pop(video_id, None)
            return self._track_state_locked(video_id, now_mono, now_wall)

    def current_fetch_info(self):
        """Return {"id": ..., "elapsed": int} or None."""
        now_mono = self._clock()
        with self._lock:
            if self._current_id is None:
                return None
            elapsed = max(0, int(now_mono - self._current_started_at))
            return {"id": self._current_id, "elapsed": elapsed}

    def paused_until_wall(self):
        """Return wall-clock deadline float if currently paused, else None."""
        now_mono = self._clock()
        with self._lock:
            if self._paused_until_mono > now_mono:
                return self._paused_until_wall
            return None

    def paused_until_str(self):
        """Return local HH:MM string if currently paused, else None."""
        until = self.paused_until_wall()
        if until is not None:
            try:
                return time.strftime("%H:%M", time.localtime(until))
            except (TypeError, ValueError, OSError):
                return None
        return None

    def _track_state_locked(self, video_id, now_mono, now_wall):
        if self.cache.has_track(video_id):
            info = self.cache.get_track_info(video_id) or {"id": video_id}
            info["state"] = "ready"
            return info
        if self._current_id == video_id:
            elapsed = max(0, int(now_mono - self._current_started_at))
            return {
                "id": video_id,
                "state": "loading",
                "elapsed": elapsed,
            }
        err = self._errors.get(video_id)
        if err is not None:
            return {
                "id": video_id,
                "state": "error",
                "error": {"code": err["code"], "message": err["message"]},
            }
        # If login is known dead (and not in signed-out mode), surface it.
        if (not self.allow_signed_out
                and self._is_login_blocked is not None
                and self._is_login_blocked()):
            return {
                "id": video_id,
                "state": "error",
                "error": {
                    "code": "login_required",
                    "message": ytdata.error_message("login_required"),
                },
            }
        return {
            "id": video_id,
            "state": "waiting",
            "queued": (video_id in self._wishes),
        }

    def _next_needed_locked(self):
        """First song in wishes that is neither cached nor already errored."""
        for vid in self._wishes:
            if self.cache.has_track(vid):
                continue
            if vid in self._errors:
                continue
            return vid
        return None

    def _cancel_current_locked(self):
        if self._current_handle is None:
            return
        vid = self._current_id
        self._log("fetch cancelled id=%s" % vid)
        self._current_cancelled = True
        handle = self._current_handle
        try:
            handle.terminate()
            rc = handle.wait(timeout=3.0)
            if rc is None:
                handle.kill()
                handle.wait(timeout=2.0)
        except Exception:
            pass
        self._current_id = None
        self._current_handle = None
        self._current_started_at = 0.0
        self._current_last_step_at = 0.0
        self._current_wait_credit = 0.0
        self._current_cancelled = False

    def _check_rate_limits_locked(self, now_mono, now_wall):
        """Return (ok, pause_until_mono_or_None, pause_until_wall_or_None)."""
        if self._paused_until_mono > now_mono:
            return False, self._paused_until_mono, self._paused_until_wall

        # Prune timestamps older than 24 hours.
        day_cutoff = now_mono - 86400.0
        self._fetch_times = [t for t in self._fetch_times if t > day_cutoff]

        hour_cutoff = now_mono - 3600.0
        hour_times = [t for t in self._fetch_times if t > hour_cutoff]

        if len(hour_times) >= int(self.config.max_fetches_per_hour):
            wait_s = max(1.0, (hour_times[0] + 3600.0) - now_mono)
            return False, now_mono + wait_s, now_wall + wait_s

        if len(self._fetch_times) >= int(self.config.max_fetches_per_day):
            wait_s = max(1.0, (self._fetch_times[0] + 86400.0) - now_mono)
            return False, now_mono + wait_s, now_wall + wait_s

        return True, None, None

    def _step_locked(self):
        now_mono = self._clock()
        now_wall = self._wall_clock()
        # Never clear paused errors inside the worker loop: after a pause or
        # safety stop, nothing fetches again until a new client request.
        self._sync_errors_locked(now_mono, clear_paused=False)

        # 1. Monitor active fetch if one is running.
        if self._current_handle is not None:
            rc = self._current_handle.poll()
            if rc is None:
                # Credit lock-wait time while the other queue is fetching
                # (capped at fetch_lock_wait_seconds) so waiting behind the
                # other queue does not eat into the 10-minute fetch timeout.
                dt = max(0.0, now_mono - self._current_last_step_at)
                self._current_last_step_at = now_mono
                max_wait = float(getattr(
                    self.config, "fetch_lock_wait_seconds", 300))
                if (dt > 0.0 and self._other_busy_fn is not None
                        and self._current_wait_credit < max_wait):
                    other_busy = False
                    self._lock.release()
                    try:
                        other_busy = bool(self._other_busy_fn())
                    except Exception:
                        other_busy = False
                    finally:
                        self._lock.acquire()
                    # Re-check handle in case another thread cancelled it while unlocked.
                    if self._current_handle is None:
                        return 0.1
                    if other_busy:
                        self._current_wait_credit = min(
                            max_wait, self._current_wait_credit + dt)

                # Check 10-minute fetch timeout (excluding credited lock-wait time).
                effective_elapsed = (
                    (now_mono - self._current_started_at)
                    - self._current_wait_credit
                )
                if effective_elapsed >= float(self.config.fetch_timeout_seconds):
                    vid = self._current_id
                    self._log("fetch timeout id=%s" % vid)
                    self._cancel_current_locked()
                    self._set_error_locked(
                        vid,
                        "offline",
                        "Fetching this track timed out after 10 minutes.",
                        now_mono,
                    )
                    self._wishes = []
                    return 0.1
                return 0.5
            # Active fetch finished!
            vid = self._current_id
            self._current_id = None
            self._current_handle = None
            self._current_started_at = 0.0
            self._current_last_step_at = 0.0
            self._current_wait_credit = 0.0
            self._current_cancelled = False
            self._handle_finished_locked(vid, rc, now_mono, now_wall)
            return 0.1

        # 2. Find next song to fetch.
        target = self._next_needed_locked()
        if target is None:
            return 1.0

        # 3. Wait for debounce window.
        if now_mono < self._debounce_until:
            return max(0.05, min(0.5, self._debounce_until - now_mono))

        # 4. Login gate (normal mode): stop asking YouTube until new cookies.
        if (not self.allow_signed_out
                and self._is_login_blocked is not None
                and self._is_login_blocked()):
            self._set_error_locked(
                target,
                "login_required",
                ytdata.error_message("login_required"),
                now_mono,
            )
            self._wishes = []
            self._log("fetch skipped login_required id=%s" % target)
            return 1.0

        # 5. Safety stop (rate limits / pause): stop and clear wishes so
        # nothing fetches again without a new client request.
        rate_ok, until_mono, until_wall = self._check_rate_limits_locked(
            now_mono, now_wall)
        if not rate_ok:
            msg = ytdata.format_paused_message(until_wall)
            self._set_error_locked(
                target, "paused", msg, now_mono, retry_after=until_mono)
            self._wishes = []
            self._log("fetch paused id=%s" % target)
            return 1.0

        # 6. Cache eviction & free disk check (guarded against OSError).
        try:
            has_space = self.cache.has_space_for_fetch(
                protected_ids=self._wishes, now=now_wall)
        except OSError as exc:
            err_code = "disk_full" if exc.errno == errno.ENOSPC else "internal"
            self._set_error_locked(
                target, err_code, ytdata.error_message(err_code), now_mono)
            self._wishes = []
            self._log("fetch space_check_error code=%s id=%s"
                      % (err_code, target))
            return 1.0
        if not has_space:
            self._set_error_locked(
                target,
                "disk_full",
                ytdata.error_message("disk_full"),
                now_mono,
            )
            self._wishes = []
            self._log("fetch disk_full id=%s" % target)
            return 1.0

        # 7. Start the single fetch subprocess.
        try:
            handle = self.runner.start(target)
        except Exception:
            self._set_error_locked(
                target,
                "internal",
                ytdata.error_message("internal"),
                now_mono,
            )
            self._log("fetch start_failed id=%s" % target)
            return 1.0

        self._current_id = target
        self._current_handle = handle
        self._current_started_at = now_mono
        self._current_last_step_at = now_mono
        self._current_wait_credit = 0.0
        self._current_cancelled = False
        self._fetch_times.append(now_mono)
        self._save_state_locked(now_mono, now_wall)
        self._log("fetch started id=%s" % target)
        return 0.5

    def _handle_finished_locked(self, video_id, rc, now_mono, now_wall):
        if rc == fetchcmd.EXIT_OK:
            info = self.cache.get_track_info(video_id)
            if info is None:
                self._set_error_locked(
                    video_id,
                    "internal",
                    ytdata.error_message("internal"),
                    now_mono,
                )
                self._log("fetch missing_output id=%s" % video_id)
                return

            # Section 5: after any fetch yielding only itag 140, verify login.
            # If login is gone, discard the 140 file and report login_required.
            if info.get("itag") == "140" and not self.allow_signed_out:
                if self._verify_login_is_dead_locked():
                    self.cache.delete_track(video_id)
                    self._set_error_locked(
                        video_id,
                        "login_required",
                        ytdata.error_message("login_required"),
                        now_mono,
                    )
                    self._wishes = []
                    self._log("fetch discarded_140 login_required id=%s" % video_id)
                    return

            try:
                self.cache.touch(video_id, now=now_wall)
                self.cache.enforce_limits(protected_ids=self._wishes, now=now_wall)
            except OSError as exc:
                self._log("cache post_fetch_error=%s id=%s"
                          % (exc.__class__.__name__, video_id))
            self._errors.pop(video_id, None)
            self._log("fetch ready id=%s itag=%s"
                      % (video_id, info.get("itag", "?")))
            return

        # Non-zero exit: map exit code to error code.
        code = fetchcmd.EXIT_TO_ERROR.get(rc, "internal")
        custom_msg = fetchcmd.EXIT_TO_MESSAGE.get(rc)

        if code == "paused":
            pause_s = float(self.config.pause_seconds)
            self._paused_until_mono = now_mono + pause_s
            self._paused_until_wall = now_wall + pause_s
            msg = ytdata.format_paused_message(self._paused_until_wall)
            self._set_error_locked(
                video_id, "paused", msg, now_mono,
                retry_after=self._paused_until_mono,
            )
            self._wishes = []
            self._save_state_locked(now_mono, now_wall)
            self._log("fetch rate_limited id=%s" % video_id)
            self._notify_rate_limited_locked()
            return

        # Section 5: always verify login via get_account_info() before
        # declaring the login dead, so a single-track 403 or unclear failure
        # never locks out a healthy session.
        if (code in ("login_required", "internal", "youtube_changed")
                and not self.allow_signed_out):
            if self._login_checker is not None:
                if self._verify_login_is_dead_locked():
                    self._set_error_locked(
                        video_id,
                        "login_required",
                        ytdata.error_message("login_required"),
                        now_mono,
                    )
                    self._wishes = []
                    self._log("fetch failed_login_lost id=%s" % video_id)
                    return
                if code == "login_required":
                    # Login is actually alive; do not lock out the server.
                    code = "youtube_changed"
            elif code == "login_required":
                if self._mark_login_required is not None:
                    self._mark_login_required()
                self._set_error_locked(
                    video_id,
                    "login_required",
                    ytdata.error_message("login_required"),
                    now_mono,
                )
                self._wishes = []
                self._log("fetch login_required id=%s" % video_id)
                return

        self._set_error_locked(
            video_id, code, ytdata.error_message(code, custom_msg), now_mono)
        if code in _STOP_PREFETCH_ERRORS:
            self._wishes = []
        self._log("fetch error code=%s id=%s" % (code, video_id))

    def _notify_rate_limited_locked(self):
        """Release _lock before calling on_rate_limited to avoid lock-order deadlocks."""
        cb = self._on_rate_limited
        if cb is None:
            return
        self._lock.release()
        try:
            cb()
        except Exception:
            pass
        finally:
            self._lock.acquire()

    def _verify_login_is_dead_locked(self):
        """Release _lock while calling login_checker so requests don't stall."""
        checker = self._login_checker
        if checker is None:
            return False
        self._lock.release()
        try:
            checker()
            return False
        except ytdata.YtDataError as exc:
            return exc.code == "login_required"
        except Exception:
            return False
        finally:
            self._lock.acquire()

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/fetchqueue.py and error classification."""

import errno
import os
import shutil
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import cache
import config
import fetchcmd
import fetchqueue
import ytdata


class FakeClock(object):
    def __init__(self, start=1000.0):
        self.now = float(start)

    def __call__(self):
        return self.now

    def advance(self, seconds):
        self.now += float(seconds)


class MockHandle(object):
    def __init__(self, video_id, on_finish=None):
        self.video_id = video_id
        self.returncode = None
        self.terminated = False
        self.killed = False
        self._on_finish = on_finish

    def poll(self):
        return self.returncode

    def terminate(self):
        self.terminated = True
        if self.returncode is None:
            self.returncode = fetchcmd.EXIT_TERMINATED

    def kill(self):
        self.killed = True
        if self.returncode is None:
            self.returncode = fetchcmd.EXIT_TERMINATED

    def wait(self, timeout=None):
        return self.returncode

    def complete(self, rc=0):
        if self._on_finish and rc == 0:
            self._on_finish(self.video_id)
        self.returncode = rc


class MockRunner(object):
    def __init__(self, cache_mgr, itag_by_id=None):
        self.cache = cache_mgr
        self.itag_by_id = dict(itag_by_id or {})
        self.started = []
        self.handles = []
        self.active = 0
        self.max_active = 0

    def _publish(self, vid):
        m4a = self.cache.m4a_path(vid)
        with open(m4a, "wb") as f:
            f.write(b"fake-m4a-data")
        itag = self.itag_by_id.get(vid, "141")
        self.cache.write_meta(vid, {
            "id": vid, "title": "Song " + vid, "itag": itag,
            "kbps": 128 if itag == "140" else 256, "size": 13,
        })

    def start(self, video_id):
        # Count still-running handles to verify never 2 at once.
        running = sum(1 for h in self.handles if h.returncode is None)
        self.max_active = max(self.max_active, running + 1)
        h = MockHandle(video_id, on_finish=self._publish)
        self.started.append(video_id)
        self.handles.append(h)
        return h


class FetchQueueTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.media = os.path.join(self.dir, "media")
        os.makedirs(self.media)
        self.clock = FakeClock(1000.0)
        self.wall = FakeClock(1700000000.0)
        self.cache = cache.CacheManager(
            self.media, limit_bytes=10_000_000, min_free_bytes=0,
            free_bytes_fn=lambda: 100_000_000,
        )
        self.cfg = config.ServerConfig(
            prefetch=2,
            debounce_seconds=1.5,
            max_fetches_per_hour=40,
            max_fetches_per_day=200,
            fetch_timeout_seconds=600,
            pause_seconds=3600,
        )

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def _make_queue(self, runner=None, login_checker=None,
                    is_login_blocked=None, mark_login_required=None,
                    cookie_token_fn=None, state_path=None,
                    allow_signed_out=False):
        r = runner or MockRunner(self.cache)
        q = fetchqueue.FetchQueue(
            self.cache, self.cfg, runner=r,
            login_checker=login_checker,
            is_login_blocked=is_login_blocked,
            mark_login_required=mark_login_required,
            cookie_token_fn=cookie_token_fn,
            state_path=state_path,
            allow_signed_out=allow_signed_out,
            clock=self.clock,
            wall_clock=self.wall,
        )
        return q, r

    def test_quick_skipping_10_songs_starts_at_most_2_fetches(self):
        q, r = self._make_queue()
        ids_list = ["SKIPtrack%02d" % i for i in range(10)]
        for vid in ids_list:
            q.prepare(vid)
            q.step()
            self.clock.advance(0.3)  # faster than 1.5s debounce
            self.wall.advance(0.3)
        self.assertEqual(len(r.started), 0)  # none started during rapid skip!
        # Wait out debounce after the 10th song.
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started, ["SKIPtrack09"])
        self.assertEqual(r.max_active, 1)

    def test_never_two_fetches_and_prefetch_order(self):
        q, r = self._make_queue()
        q.prepare("TRK00000001", ["TRK00000002", "TRK00000003", "TRK00000004"])
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started, ["TRK00000001"])
        # Calling step while first is still running must NOT start a second.
        q.step()
        self.assertEqual(r.started, ["TRK00000001"])
        self.assertEqual(q.get_track_state("TRK00000001")["state"], "loading")
        self.assertEqual(q.get_track_state("TRK00000002")["state"], "waiting")

        # Complete #1 -> starts #2; complete #2 -> starts #3; #4 is beyond prefetch=2!
        r.handles[0].complete(0)
        q.step()  # finishes #1
        q.step()  # starts #2
        self.assertEqual(r.started, ["TRK00000001", "TRK00000002"])
        r.handles[1].complete(0)
        q.step()
        q.step()
        self.assertEqual(r.started, ["TRK00000001", "TRK00000002", "TRK00000003"])
        r.handles[2].complete(0)
        q.step()
        q.step()
        # #4 is NOT fetched because prefetch=2 -> only primary + 2 next.
        self.assertEqual(len(r.started), 3)
        self.assertEqual(r.max_active, 1)

    def test_new_wishes_cancel_unwanted_active_fetch_and_keep_wanted(self):
        q, r = self._make_queue()
        q.prepare("TRK00000001", ["TRK00000002"])
        self.clock.advance(2.0)
        q.step()
        h1 = r.handles[0]
        self.assertFalse(h1.terminated)

        # Polling with SAME wishes must NOT cancel h1.
        q.prepare("TRK00000001", ["TRK00000002"])
        self.assertFalse(h1.terminated)

        # Replacing wishes with unrelated song cancels h1 immediately!
        q.prepare("TRK00000099")
        self.assertTrue(h1.terminated)
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started, ["TRK00000001", "TRK00000099"])

    def test_no_automatic_retry_on_error(self):
        q, r = self._make_queue()
        q.prepare("TRK00000001", ["TRK00000002"])
        self.clock.advance(2.0)
        q.step()
        r.handles[0].complete(fetchcmd.EXIT_NOT_AVAILABLE)
        q.step()
        st = q.get_track_state("TRK00000001")
        self.assertEqual(st["state"], "error")
        self.assertEqual(st["error"]["code"], "not_available")

        # Repeated steps and repeated polls with same wishes never retry #1.
        q.prepare("TRK00000001", ["TRK00000002"])
        self.clock.advance(10.0)
        q.step()  # moves on to #2, does NOT retry #1
        self.assertEqual(r.started, ["TRK00000001", "TRK00000002"])

    def test_hourly_safety_stop_and_rate_limit_pause(self):
        self.cfg = config.ServerConfig(
            prefetch=0, debounce_seconds=0.0,
            max_fetches_per_hour=2, max_fetches_per_day=10,
            pause_seconds=3600,
        )
        q, r = self._make_queue()
        for i in range(2):
            vid = "LIM0000000%d" % i
            q.prepare(vid)
            q.step()
            r.handles[-1].complete(0)
            q.step()
        # 3rd fetch in the same hour is blocked by safety stop!
        q.prepare("LIM00000002")
        q.step()
        st = q.get_track_state("LIM00000002")
        self.assertEqual(st["state"], "error")
        self.assertEqual(st["error"]["code"], "paused")
        self.assertEqual(len(r.started), 2)

        # yt-dlp rate-limit exit triggers 1-hour pause.
        self.clock.advance(3700)
        self.wall.advance(3700)
        q.prepare("LIM00000003")
        q.step()
        r.handles[-1].complete(fetchcmd.EXIT_PAUSED)
        q.step()
        self.assertIsNotNone(q.paused_until_str())
        q.prepare("LIM00000004")
        q.step()
        self.assertEqual(q.get_track_state("LIM00000004")["error"]["code"],
                         "paused")

    def test_10_minute_timeout_stops_stuck_fetch(self):
        q, r = self._make_queue()
        q.prepare("STUCK000001")
        self.clock.advance(2.0)
        q.step()
        h = r.handles[0]
        self.clock.advance(601.0)
        q.step()
        self.assertTrue(h.terminated)
        self.assertEqual(q.get_track_state("STUCK000001")["state"], "error")

    def test_itag_140_discards_file_when_login_is_dead_and_keeps_when_ok(self):
        # Case 1: dead login -> discard 140, report login_required
        runner = MockRunner(self.cache, itag_by_id={"VID140dead1": "140"})

        def dead_check():
            raise ytdata.YtDataError("login_required")

        q, r = self._make_queue(runner=runner, login_checker=dead_check)
        q.prepare("VID140dead1")
        self.clock.advance(2.0)
        q.step()
        r.handles[0].complete(0)
        q.step()
        self.assertFalse(self.cache.has_track("VID140dead1"))
        st = q.get_track_state("VID140dead1")
        self.assertEqual(st["state"], "error")
        self.assertEqual(st["error"]["code"], "login_required")

        # Case 2: valid login (official video) -> keep 140 file!
        runner2 = MockRunner(self.cache, itag_by_id={"VID140good1": "140"})
        q2, r2 = self._make_queue(runner=runner2, login_checker=lambda: "DemoUser")
        q2.prepare("VID140good1")
        self.clock.advance(2.0)
        q2.step()
        r2.handles[0].complete(0)
        q2.step()
        self.assertTrue(self.cache.has_track("VID140good1"))
        st2 = q2.get_track_state("VID140good1")
        self.assertEqual(st2["state"], "ready")
        self.assertEqual(st2["itag"], "140")

    def test_finding2_errors_clear_on_next_reload_new_cookies_and_pause_expiry(self):
        # 1. Track fails offline; a day later clicking Next or reloading retries!
        q, r = self._make_queue()
        q.prepare("OFFtrack001", ["OFFtrack002", "OFFtrack003"])
        self.clock.advance(2.0)
        q.step()
        r.handles[-1].complete(fetchcmd.EXIT_OFFLINE)
        q.step()
        self.assertEqual(q.get_track_state("OFFtrack001")["state"], "error")
        # Prefetch stopped after offline (V2 finding 3): only 1 fetch started!
        q.step()
        self.assertEqual(len(r.started), 1)

        # Background step() ticks alone NEVER retry even a day later.
        self.clock.advance(86400.0)
        self.wall.advance(86400.0)
        q.step()
        self.assertEqual(len(r.started), 1)

        # Clicking Next (OFFtrack002 becomes primary) fetches it!
        q.prepare("OFFtrack002", ["OFFtrack003"])
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started[-1], "OFFtrack002")
        r.handles[-1].complete(0)
        q.step()
        self.assertEqual(q.get_track_state("OFFtrack002")["state"], "ready")

        # Reloading OFFtrack001 after cooldown (>1h) clears its error & fetches!
        q.prepare("OFFtrack001", ["OFFtrack002"])
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started[-1], "OFFtrack001")

        # 2. login_required clears immediately when new cookies arrive
        token = ["tok1"]
        blocked = [True]
        q2, r2 = self._make_queue(
            is_login_blocked=lambda: blocked[0],
            cookie_token_fn=lambda: token[0],
        )
        q2.prepare("LOGtrack001")
        self.clock.advance(2.0)
        q2.step()
        self.assertEqual(q2.get_track_state("LOGtrack001")["error"]["code"],
                         "login_required")
        # User installs new cookies -> token changes, login no longer blocked
        token[0] = "tok2"
        blocked[0] = False
        st = q2.prepare("LOGtrack001")[0]
        self.assertEqual(st["state"], "waiting")
        self.clock.advance(2.0)
        q2.step()
        self.assertEqual(r2.started, ["LOGtrack001"])

        # 3. Paused error clears on client call once pause expires, NOT on worker idle
        q3, r3 = self._make_queue()
        q3.prepare("PAUtrack001", ["PAUtrack002"])
        self.clock.advance(2.0)
        q3.step()
        r3.handles[0].complete(fetchcmd.EXIT_PAUSED)
        q3.step()
        self.assertEqual(q3.get_track_state("PAUtrack001")["error"]["code"],
                         "paused")
        # Advance past 1-hour pause: worker step() does NOT fetch anything!
        self.clock.advance(3700.0)
        self.wall.advance(3700.0)
        q3.step()
        self.assertEqual(len(r3.started), 1)
        # Client check sees cleared paused state (unqueued) until new prepare
        st3 = q3.get_track_state("PAUtrack001")
        self.assertEqual(st3["state"], "waiting")
        self.assertFalse(st3["queued"])

    def test_v2_finding1_no_automatic_retry_after_rate_limit_or_safety_stop(self):
        # Reproducer from V2 finding 1: fetch always exits EXIT_PAUSED (12),
        # single prepare(), then 5 hours idle -> MUST NOT retry on its own!
        q, r = self._make_queue()
        q.prepare("RATElim0001")
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(len(r.started), 1)
        r.handles[0].complete(fetchcmd.EXIT_PAUSED)
        q.step()

        # Simulate 5 hours idle with periodic worker steps (no client requests).
        for _ in range(300):
            self.clock.advance(60.0)
            self.wall.advance(60.0)
            q.step()
        self.assertEqual(len(r.started), 1)

        # Only a new client request after pause expires starts a new fetch.
        q.prepare("RATElim0001")
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(len(r.started), 2)

        # Same for hourly safety stop (40/h): deferred song must NOT start by itself.
        self.cfg = config.ServerConfig(
            prefetch=0, debounce_seconds=0.0,
            max_fetches_per_hour=2, max_fetches_per_day=10,
        )
        q2, r2 = self._make_queue()
        for i in range(2):
            q2.prepare("SAFE000000%d" % i)
            q2.step()
            r2.handles[-1].complete(0)
            q2.step()
        q2.prepare("SAFE0000002")
        q2.step()
        self.assertEqual(q2.get_track_state("SAFE0000002")["error"]["code"], "paused")
        self.assertEqual(len(r2.started), 2)

        # 5 hours idle -> ZERO automatic fetches!
        for _ in range(300):
            self.clock.advance(60.0)
            self.wall.advance(60.0)
            q2.step()
        self.assertEqual(len(r2.started), 2)

        # New client prepare() works now that hourly window rolled over.
        q2.prepare("SAFE0000002")
        q2.step()
        self.assertEqual(len(r2.started), 3)

    def test_v2_finding2_repeated_prepare_does_not_retry_failed_song(self):
        # Reproducer from V2 finding 2: re-posting prepare every 5s for 100s
        # after an offline error must NOT trigger repeated fetches!
        q, r = self._make_queue()
        q.prepare("POLLerr0001")
        self.clock.advance(2.0)
        q.step()
        r.handles[0].complete(fetchcmd.EXIT_OFFLINE)
        q.step()
        self.assertEqual(len(r.started), 1)

        for _ in range(20):
            self.clock.advance(5.0)
            self.wall.advance(5.0)
            q.prepare("POLLerr0001")
            q.step()
        self.assertEqual(len(r.started), 1)

        # Explicit retry=True DOES retry immediately.
        q.prepare("POLLerr0001", retry=True)
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(len(r.started), 2)

    def test_v2_finding3_systemic_failure_stops_prefetch(self):
        for exit_code in (fetchcmd.EXIT_OFFLINE, fetchcmd.EXIT_YOUTUBE_CHANGED,
                          fetchcmd.EXIT_PAUSED, fetchcmd.EXIT_LOGIN_REQUIRED):
            q, r = self._make_queue()
            q.prepare("SYSerr00001", ["SYSerr00002", "SYSerr00003"])
            self.clock.advance(2.0)
            q.step()
            r.handles[0].complete(exit_code)
            q.step()
            # Must NOT move on to prefetch SYSerr00002 or SYSerr00003!
            for _ in range(5):
                self.clock.advance(5.0)
                self.wall.advance(5.0)
                q.step()
            self.assertEqual(r.started, ["SYSerr00001"],
                             "prefetch continued after exit %d" % exit_code)

    def test_v2_finding6_worker_thread_survives_oserror(self):
        # Real worker thread survives OSError from space check and keeps running.
        q, r = self._make_queue()
        self.cfg.debounce_seconds = 0.0
        fail_once = [True]
        orig_has_space = self.cache.has_space_for_fetch

        def flaky_space(*a, **kw):
            if fail_once[0]:
                fail_once[0] = False
                raise OSError(errno.ENOSPC, "No space left on device")
            return orig_has_space(*a, **kw)

        self.cache.has_space_for_fetch = flaky_space
        q.start()
        try:
            q.prepare("ERRdisk0001")
            for _ in range(40):
                if q.get_track_state("ERRdisk0001")["state"] == "error":
                    break
                time.sleep(0.02)
            self.assertEqual(q.get_track_state("ERRdisk0001")["error"]["code"],
                             "disk_full")
            self.assertTrue(q._thread.is_alive())

            # Next request succeeds on the still-alive worker thread!
            q.prepare("OKtrack0002")
            for _ in range(40):
                if r.started:
                    break
                time.sleep(0.02)
            self.assertEqual(r.started, ["OKtrack0002"])
        finally:
            q.stop()

    def test_v2_finding8_pause_and_counters_persist_across_restart(self):
        state_file = os.path.join(self.dir, "queue-state.json")
        self.cfg = config.ServerConfig(
            prefetch=0, debounce_seconds=0.0,
            max_fetches_per_hour=2, max_fetches_per_day=10,
            pause_seconds=3600,
        )
        q1, r1 = self._make_queue(state_path=state_file)
        q1.prepare("PER00000001")
        q1.step()
        r1.handles[0].complete(0)
        q1.step()
        q1.prepare("PER00000002")
        q1.step()
        r1.handles[1].complete(fetchcmd.EXIT_PAUSED)
        q1.step()
        self.assertIsNotNone(q1.paused_until_str())

        # Simulate server restart with a brand-new FetchQueue on same state_file.
        q2, r2 = self._make_queue(state_path=state_file)
        self.assertIsNotNone(q2.paused_until_str())
        q2.prepare("PER00000003")
        q2.step()
        self.assertEqual(q2.get_track_state("PER00000003")["error"]["code"],
                         "paused")
        self.assertEqual(r2.started, [])

        # Also check hourly counter persisted even without a rate-limit pause:
        state_file2 = os.path.join(self.dir, "queue-state2.json")
        q3, r3 = self._make_queue(state_path=state_file2)
        for i in range(2):
            q3.prepare("CNT0000000%d" % i)
            q3.step()
            r3.handles[-1].complete(0)
            q3.step()
        # Restarted queue immediately knows 2 fetches already ran this hour!
        q4, r4 = self._make_queue(state_path=state_file2)
        q4.prepare("CNT00000002")
        q4.step()
        self.assertEqual(q4.get_track_state("CNT00000002")["error"]["code"],
                         "paused")
        self.assertEqual(r4.started, [])

    def test_finding4_http_403_checks_login_and_does_not_lock_out_healthy_session(self):
        marked = []
        q, r = self._make_queue(
            login_checker=lambda: "DemoUser",  # login IS healthy!
            mark_login_required=lambda: marked.append(True),
        )
        # Simulate yt-dlp returning 403 -> EXIT_YOUTUBE_CHANGED
        q.prepare("TRK403track")
        self.clock.advance(2.0)
        q.step()
        r.handles[0].complete(fetchcmd.EXIT_YOUTUBE_CHANGED)
        q.step()
        self.assertEqual(marked, [])
        self.assertEqual(q.get_track_state("TRK403track")["error"]["code"],
                         "youtube_changed")

        # Even if g4-fetch exits EXIT_LOGIN_REQUIRED while login_checker says ok,
        # the server is NOT locked out.
        q.prepare("TRK401false")
        self.clock.advance(2.0)
        q.step()
        r.handles[-1].complete(fetchcmd.EXIT_LOGIN_REQUIRED)
        q.step()
        self.assertEqual(marked, [])
        self.assertNotEqual(q.get_track_state("TRK401false")["error"]["code"],
                            "login_required")

    def test_minor_prefetch_cancelled_when_uncached_song_becomes_primary(self):
        q, r = self._make_queue()
        # Pre-cache A so prefetch starts B immediately.
        r._publish("PRItrack00A")
        q.prepare("PRItrack00A", ["PRItrack00B"])
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started, ["PRItrack00B"])
        h_b = r.handles[0]
        self.assertFalse(h_b.terminated)

        # Now user picks uncached X whose next is still B -> B must be
        # cancelled so X is not delayed behind a background prefetch!
        q.prepare("PRItrack00X", ["PRItrack00B"])
        self.assertTrue(h_b.terminated)
        self.clock.advance(2.0)
        q.step()
        self.assertEqual(r.started, ["PRItrack00B", "PRItrack00X"])


class ClassifyYtDlpErrorTests(unittest.TestCase):
    def test_error_patterns(self):
        cases = [
            ("ERROR: This content isn't available, rate-limited by YouTube for up to an hour",
             False, "paused", fetchcmd.EXIT_PAUSED),
            ("ERROR: Sign in to confirm you're not a bot",
             False, "paused", fetchcmd.EXIT_PAUSED),
            ("ERROR: unable to download video data: HTTP Error 403: Forbidden",
             False, "youtube_changed", fetchcmd.EXIT_YOUTUBE_CHANGED),
            ("ERROR: Sign in to confirm your age",
             False, "not_available", fetchcmd.EXIT_NOT_AVAILABLE),
            ("ERROR: HTTP Error 401: Unauthorized",
             False, "login_required", fetchcmd.EXIT_LOGIN_REQUIRED),
            ("ERROR: some generic error",
             True, "login_required", fetchcmd.EXIT_LOGIN_REQUIRED),
            ("ERROR: Video unavailable",
             False, "not_available", fetchcmd.EXIT_NOT_AVAILABLE),
            ("ERROR: Private video",
             False, "not_available", fetchcmd.EXIT_NOT_AVAILABLE),
            ("ERROR: Unable to download webpage: Temporary failure in name resolution",
             False, "offline", fetchcmd.EXIT_OFFLINE),
            ("ERROR: Requested format is not available",
             False, "youtube_changed", fetchcmd.EXIT_YOUTUBE_CHANGED),
            ("ERROR: something completely unexpected",
             False, "internal", fetchcmd.EXIT_INTERNAL),
        ]
        for stderr, lost, exp_code, exp_exit in cases:
            code, rc = fetchcmd.classify_ytdlp_error(stderr, login_lost=lost)
            self.assertEqual((code, rc), (exp_code, exp_exit), stderr)


if __name__ == "__main__":
    unittest.main()

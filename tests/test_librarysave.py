# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for pi/lib/librarysave.py (Part B: Save to YouTube Music).

Covers acceptance criteria B1, B2, B3, and log privacy using offline fakes only.
"""

import json
import os
import shutil
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: F401

import librarysave
import ytdata


class YTMusicGatedError(Exception):
    """Fake ytmusicapi gated exception for testing."""


class _FakeClient(object):
    def __init__(self, brand_account="", create_result="PLcreated00001",
                 create_exc=None, readback_tracks=None, readback_exc=None):
        user = {}
        if brand_account:
            user["onBehalfOfUser"] = brand_account
        self.context = {"context": {"user": user}}
        self.create_result = create_result
        self.create_exc = create_exc
        self.readback_tracks = readback_tracks
        self.readback_exc = readback_exc
        self.create_calls = []
        self.readback_calls = []

    def create_playlist(self, title, description, privacy_status="PRIVATE",
                        video_ids=None):
        self.create_calls.append({
            "title": title,
            "description": description,
            "privacy_status": privacy_status,
            "video_ids": list(video_ids or []),
        })
        if self.create_exc is not None:
            raise self.create_exc
        return self.create_result

    def get_playlist(self, playlist_id, limit=200):
        self.readback_calls.append((playlist_id, limit))
        if self.readback_exc is not None:
            raise self.readback_exc
        if self.readback_tracks is not None:
            return {"title": "Saved", "tracks": list(self.readback_tracks)}
        last_vids = self.create_calls[-1]["video_ids"] if self.create_calls else []
        return {
            "title": "Saved",
            "tracks": [
                {"videoId": v, "title": "Song " + v, "isAvailable": True}
                for v in last_vids
            ],
        }


class _FakeDataService(object):
    def __init__(self, client, account="Demo User", brand_account="",
                 allow_signed_out=False, pause_until=None):
        self._api_lock = threading.Lock()
        self._state_lock = threading.Lock()
        self._playlists_cache = (9999999999.0, [{"id": "LM", "title": "Liked Music"}])
        self._client = client
        self._account = account
        self.brand_account = brand_account
        self.allow_signed_out = allow_signed_out
        self._pause_until = pause_until
        self.rate_limit_hits = 0

    def _pause_check(self):
        return self._pause_until

    def _get_auth_client_locked(self):
        return self._client

    def _verify_account_locked(self, client):
        del client
        return self._account

    def _handle_rate_limit(self, err):
        self.rate_limit_hits += 1
        return err


class ValidateCreateParamsTests(unittest.TestCase):
    def test_valid_params_accepted(self):
        title, vids, account, req_id = librarysave.validate_create_params({
            "title": ["Cool Jazz"],
            "ids": ["aqz-KE-bpKQ,DEVtrack002,DEVtrack003"],
            "account": ["Demo User"],
            "request_id": ["abcd1234ef567890"],
        })
        self.assertEqual(title, "Cool Jazz")
        self.assertEqual(vids, ["aqz-KE-bpKQ", "DEVtrack002", "DEVtrack003"])
        self.assertEqual(account, "Demo User")
        self.assertEqual(req_id, "abcd1234ef567890")

    def test_exact_limits_accepted_and_one_above_rejected(self):
        vids_100 = ["VID%08d" % i for i in range(100)]
        title, vids, _, _ = librarysave.validate_create_params({
            "title": ["A" * 100],
            "ids": [",".join(vids_100)],
            "account": ["Demo User"],
            "request_id": ["req_12345678"],
        })
        self.assertEqual(len(title), 100)
        self.assertEqual(len(vids), 100)

        # Title 101 chars rejected
        with self.assertRaises(ytdata.YtDataError) as ctx:
            librarysave.validate_create_params({
                "title": ["A" * 101],
                "ids": ["aqz-KE-bpKQ"],
                "account": ["Demo User"],
                "request_id": ["req_12345678"],
            })
        self.assertEqual(ctx.exception.code, "bad_request")

        # 101 IDs rejected
        vids_101 = ["VID%08d" % i for i in range(101)]
        with self.assertRaises(ytdata.YtDataError) as ctx:
            librarysave.validate_create_params({
                "title": ["Cool"],
                "ids": [",".join(vids_101)],
                "account": ["Demo User"],
                "request_id": ["req_12345678"],
            })
        self.assertEqual(ctx.exception.code, "bad_request")

    def test_b2_rejects_extra_fields_bad_ids_duplicates_angle_brackets_controls(self):
        base = {
            "title": ["Cool Jazz"],
            "ids": ["aqz-KE-bpKQ,DEVtrack002"],
            "account": ["Demo User"],
            "request_id": ["req_12345678"],
        }
        bad_variants = [
            dict(base, privacy=["PUBLIC"]),
            dict(base, privacy_status=["PUBLIC"]),
            dict(base, extra=["1"]),
            dict(base, title=["Cool <Jazz"]),
            dict(base, title=["Cool >Jazz"]),
            dict(base, title=["Cool\nJazz"]),
            dict(base, title=["   "]),
            dict(base, ids=[""]),
            dict(base, ids=["not_valid_id"]),
            dict(base, ids=["aqz-KE-bpKQ,aqz-KE-bpKQ"]),
            dict(base, account=[""]),
            dict(base, account=["Demo User\x00"]),
            dict(base, request_id=["short"]),
            dict(base, request_id=["bad space id!"]),
            {k: v for k, v in base.items() if k != "request_id"},
            dict(base, title=["One", "Two"]),
        ]
        for variant in bad_variants:
            with self.assertRaises(ytdata.YtDataError) as ctx:
                librarysave.validate_create_params(variant)
            self.assertEqual(ctx.exception.code, "bad_request", variant)


class LibrarySaveServiceTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="g4-libsave-test-")
        self.state_path = os.path.join(self.dir, "library-save-state.json")
        self.now = [1700000000.0]
        self.logs = []

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def _make_svc(self, client, data, enabled=True):
        return librarysave.LibrarySaveService(
            data,
            state_path=self.state_path,
            enabled=enabled,
            clock=lambda: self.now[0],
            log_fn=self.logs.append,
        )

    def test_b1_creates_private_playlist_in_order_and_invalidates_cache(self):
        client = _FakeClient(brand_account="100000000000000000001")
        data = _FakeDataService(
            client, account="Demo User", brand_account="100000000000000000001",
        )
        svc = self._make_svc(client, data)
        vids = ["DEVtrack003", "aqz-KE-bpKQ", "DEVtrack002"]

        res = svc.create_playlist("Cool Jazz", vids, "Demo User", "req_b1_0001")
        self.assertTrue(res["ok"])
        self.assertEqual(res["id"], "PLcreated00001")
        self.assertEqual(res["requested_count"], 3)
        self.assertEqual(res["saved_count"], 3)
        self.assertTrue(res["verified"])
        self.assertIsNone(data._playlists_cache)

        # Fake client saw exactly one PRIVATE create_playlist with exact order
        self.assertEqual(len(client.create_calls), 1)
        call = client.create_calls[0]
        self.assertEqual(call["privacy_status"], "PRIVATE")
        self.assertEqual(call["title"], "Cool Jazz")
        self.assertEqual(call["video_ids"], vids)

        # Logs contain only outcome and counts, never title or account name
        joined = "\n".join(self.logs)
        self.assertIn("result=ok", joined)
        self.assertIn("requested=3 saved=3", joined)
        self.assertNotIn("Cool Jazz", joined)
        self.assertNotIn("Demo User", joined)

    def test_readback_failure_still_succeeds_and_partial_readback_reports_count(self):
        # Read-back exception still counts as successful
        client = _FakeClient(readback_exc=RuntimeError("boom"))
        data = _FakeDataService(client, account="Demo User")
        svc = self._make_svc(client, data)
        res = svc.create_playlist("My List", ["aqz-KE-bpKQ", "DEVtrack002"],
                                  "Demo User", "req_rb_fail1")
        self.assertTrue(res["ok"])
        self.assertEqual(res["requested_count"], 2)
        self.assertEqual(res["saved_count"], 2)
        self.assertFalse(res["verified"])

        # Partial read-back reports fewer saved songs
        client2 = _FakeClient(
            create_result="PLcreated00002",
            readback_tracks=[{"videoId": "aqz-KE-bpKQ", "title": "One", "isAvailable": True}],
        )
        data2 = _FakeDataService(client2, account="Demo User")
        svc2 = self._make_svc(client2, data2)
        res2 = svc2.create_playlist("My List 2", ["aqz-KE-bpKQ", "DEVtrack002"],
                                    "Demo User", "req_rb_part1")
        self.assertTrue(res2["ok"])
        self.assertEqual(res2["requested_count"], 2)
        self.assertEqual(res2["saved_count"], 1)
        self.assertTrue(res2["verified"])

    def test_b2_refuses_without_writing_on_all_guards(self):
        # 1. Switched off (playlist_save = no)
        client = _FakeClient()
        data = _FakeDataService(client, account="Demo User")
        svc = self._make_svc(client, data, enabled=False)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_off_0001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client.create_calls), 0)

        # 2. Signed out
        data_so = _FakeDataService(client, account="Demo User", allow_signed_out=True)
        svc_so = self._make_svc(client, data_so)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_so.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_so_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client.create_calls), 0)

        # 3. Active YouTube pause
        data_p = _FakeDataService(client, account="Demo User", pause_until=self.now[0] + 600)
        svc_p = self._make_svc(client, data_p)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_p.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_pa_00001")
        self.assertEqual(ctx.exception.code, "paused")
        self.assertEqual(len(client.create_calls), 0)

        # 4. Other account name
        data_acc = _FakeDataService(client, account="SomeoneElse")
        svc_acc = self._make_svc(client, data_acc)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_acc.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_ac_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client.create_calls), 0)

        # 5. Missing brand ID when configured (open_client TypeError dropped user=)
        client_no_brand = _FakeClient(brand_account="")
        data_brand = _FakeDataService(
            client_no_brand, account="Demo User", brand_account="100000000000000000001",
        )
        svc_brand = self._make_svc(client_no_brand, data_brand)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_brand.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_br_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client_no_brand.create_calls), 0)

        # 6. Wrong brand ID
        client_wrong_brand = _FakeClient(brand_account="999999999999999999999")
        data_wbrand = _FakeDataService(
            client_wrong_brand, account="Demo User", brand_account="100000000000000000001",
        )
        svc_wbrand = self._make_svc(client_wrong_brand, data_wbrand)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_wbrand.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_wb_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client_wrong_brand.create_calls), 0)

        # 7. Unexpected brand ID when none configured
        client_extra_brand = _FakeClient(brand_account="100000000000000000001")
        data_ebrand = _FakeDataService(client_extra_brand, account="Demo User", brand_account="")
        svc_ebrand = self._make_svc(client_extra_brand, data_ebrand)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_ebrand.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_eb_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client_extra_brand.create_calls), 0)

    def test_b2_hourly_and_daily_limits_persist_across_restart(self):
        client = _FakeClient()
        data = _FakeDataService(client, account="Demo User")
        svc = self._make_svc(client, data)

        # 5 saves within an hour succeed
        for i in range(5):
            svc.create_playlist("List %d" % i, ["aqz-KE-bpKQ"], "Demo User", "req_hr_%04d" % i)
        self.assertEqual(len(client.create_calls), 5)

        # 6th within the same hour refused even after restart (new service instance)
        svc_restarted = self._make_svc(client, data)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_restarted.create_playlist("List 6", ["aqz-KE-bpKQ"], "Demo User", "req_hr_0006")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertIn("per hour", ctx.exception.message)
        self.assertEqual(len(client.create_calls), 5)

        # Advance 61 minutes -> 5 more succeed (total 10/day)
        self.now[0] += 3660.0
        for i in range(5):
            svc_restarted.create_playlist(
                "List2 %d" % i, ["aqz-KE-bpKQ"], "Demo User", "req_dy_%04d" % i,
            )
        self.assertEqual(len(client.create_calls), 10)

        # Advance another 61 minutes (still same 24h day) -> 11th refused on daily limit
        self.now[0] += 3660.0
        svc_restarted2 = self._make_svc(client, data)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_restarted2.create_playlist("List 11", ["aqz-KE-bpKQ"], "Demo User", "req_dy_0011")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertIn("per day", ctx.exception.message)
        self.assertEqual(len(client.create_calls), 10)

    def test_b3_timeout_broken_answer_gated_rate_limit_and_restart_never_write_twice(self):
        # 1. Timeout -> save_unknown with required message, replay never writes again
        client_to = _FakeClient(create_exc=TimeoutError("read timed out"))
        data_to = _FakeDataService(client_to, account="Demo User")
        svc_to = self._make_svc(client_to, data_to)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_to.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_to_00001")
        self.assertEqual(ctx.exception.code, "save_unknown")
        self.assertEqual(ctx.exception.message, librarysave.SAVE_UNKNOWN_MESSAGE)
        self.assertEqual(len(client_to.create_calls), 1)
        # Replay same request_id after restart -> still save_unknown, NO second write
        svc_to2 = self._make_svc(client_to, data_to)
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc_to2.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_to_00001")
        self.assertEqual(ctx2.exception.code, "save_unknown")
        self.assertEqual(len(client_to.create_calls), 1)

        # 2. Broken answer (dict instead of playlist id) -> save_unknown, no second write
        client_bad = _FakeClient(create_result={"unexpected": "dict"})
        data_bad = _FakeDataService(client_bad, account="Demo User")
        svc_bad = self._make_svc(client_bad, data_bad)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_bad.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_bad_0001")
        self.assertEqual(ctx.exception.code, "save_unknown")
        self.assertEqual(len(client_bad.create_calls), 1)
        with self.assertRaises(ytdata.YtDataError):
            svc_bad.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_bad_0001")
        self.assertEqual(len(client_bad.create_calls), 1)

        # 3. Gated exception -> save_refused (409), replay returns save_refused without retry
        client_gate = _FakeClient(create_exc=YTMusicGatedError("dialog required"))
        data_gate = _FakeDataService(client_gate, account="Demo User")
        svc_gate = self._make_svc(client_gate, data_gate)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_gate.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_gt_00001")
        self.assertEqual(ctx.exception.code, "save_refused")
        self.assertEqual(len(client_gate.create_calls), 1)
        with self.assertRaises(ytdata.YtDataError) as ctx2:
            svc_gate.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_gt_00001")
        self.assertEqual(ctx2.exception.code, "save_refused")
        self.assertEqual(len(client_gate.create_calls), 1)

        # 4. Restart in the middle (state file has "pending" on disk) -> save_unknown, ZERO writes
        with open(self.state_path, "w", encoding="utf-8") as fh:
            json.dump({
                "timestamps": [self.now[0]],
                "requests": {
                    "req_crash_01": {
                        "status": "pending",
                        "created_at": self.now[0],
                        "requested_count": 2,
                    }
                },
            }, fh)
        client_crash = _FakeClient()
        data_crash = _FakeDataService(client_crash, account="Demo User")
        svc_crash = self._make_svc(client_crash, data_crash)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_crash.create_playlist("Cool", ["aqz-KE-bpKQ", "DEVtrack002"],
                                      "Demo User", "req_crash_01")
        self.assertEqual(ctx.exception.code, "save_unknown")
        self.assertEqual(ctx.exception.message, librarysave.SAVE_UNKNOWN_MESSAGE)
        self.assertEqual(len(client_crash.create_calls), 0)

        # 5. Replay of completed request_id after restart returns stored ok result, ZERO new writes
        res1 = svc_crash.create_playlist("Once", ["aqz-KE-bpKQ"], "Demo User", "req_ok_00001")
        self.assertEqual(len(client_crash.create_calls), 1)
        svc_after_restart = self._make_svc(client_crash, data_crash)
        res2 = svc_after_restart.create_playlist("Once", ["aqz-KE-bpKQ"], "Demo User", "req_ok_00001")
        self.assertEqual(res2["id"], res1["id"])
        self.assertEqual(len(client_crash.create_calls), 1)

        # 6. HTTP 429 during create triggers global rate-limit handler
        client_429 = _FakeClient(create_exc=RuntimeError("HTTP 429 Too Many Requests"))
        data_429 = _FakeDataService(client_429, account="Demo User")
        svc_429 = self._make_svc(client_429, data_429)
        with self.assertRaises(ytdata.YtDataError) as ctx:
            svc_429.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_429_0001")
        self.assertEqual(ctx.exception.code, "paused")
        self.assertEqual(data_429.rate_limit_hits, 1)

    def test_damaged_state_file_kept_aside_and_saving_refused(self):
        bad_payloads = [
            "{{{ not valid json",
            json.dumps(["not", "a", "dict"]),
            json.dumps({"timestamps": "wrong", "requests": {}}),
            json.dumps({"timestamps": [True], "requests": {}}),
            json.dumps({"timestamps": [], "requests": {"r1": {"status": "bogus"}}}),
        ]
        for idx, raw in enumerate(bad_payloads):
            path = os.path.join(self.dir, "damaged-%d.json" % idx)
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(raw)
            client = _FakeClient()
            data = _FakeDataService(client, account="Demo User")
            svc = librarysave.LibrarySaveService(
                data, state_path=path, clock=lambda: self.now[0], log_fn=self.logs.append,
            )
            self.assertTrue(svc.state_damaged, raw)
            self.assertFalse(os.path.exists(path), "damaged file must be moved aside")
            self.assertIsNotNone(svc.damaged_backup_path)
            self.assertTrue(os.path.isfile(svc.damaged_backup_path))
            with open(svc.damaged_backup_path, "r", encoding="utf-8") as fh:
                self.assertEqual(fh.read(), raw)

            with self.assertRaises(ytdata.YtDataError) as ctx:
                svc.create_playlist("Cool", ["aqz-KE-bpKQ"], "Demo User", "req_dmg_%04d" % idx)
            self.assertEqual(ctx.exception.code, "save_refused")
            self.assertEqual(len(client.create_calls), 0)
            self.assertFalse(os.path.exists(path), "must not create fresh state while damaged")


if __name__ == "__main__":
    unittest.main()

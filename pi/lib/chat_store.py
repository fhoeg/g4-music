# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Persistent per-buddy chat history, conversation IDs, and rate limits (stdlib only).

All files under `var_dir` (/var/lib/g4chat) are written atomically with mode 0600.
"""

import json
import os
import threading
import time

MAX_HISTORY_MESSAGES = 100


def _atomic_write_json(path, obj):
    parent = os.path.dirname(path)
    if parent and not os.path.isdir(parent):
        os.makedirs(parent, mode=0o700, exist_ok=True)
    tmp = "%s.tmp.%d.%d" % (path, os.getpid(), threading.get_ident())
    data = json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=True).encode("utf-8")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


class ChatStore(object):
    """Thread-safe store for buddy histories, conversation IDs, and rate limits."""

    def __init__(self, var_dir, max_per_minute=6, max_per_day=150,
                 conversation_idle_hours=6.0, clock=None):
        self._var_dir = var_dir
        self._max_per_minute = int(max_per_minute)
        self._max_per_day = int(max_per_day)
        self._idle_seconds = float(conversation_idle_hours) * 3600.0
        self._clock = clock or time.time
        self._lock = threading.Lock()
        self._recent_ts = []
        os.makedirs(self._var_dir, mode=0o700, exist_ok=True)
        self._usage = self._load_usage_unlocked()

    def _today_str(self, now=None):
        t = self._clock() if now is None else now
        return time.strftime("%Y-%m-%d", time.localtime(t))

    def _usage_path(self):
        return os.path.join(self._var_dir, "usage.json")

    def _history_path(self, buddy_id):
        return os.path.join(self._var_dir, "history_%s.json" % buddy_id)

    def _load_usage_unlocked(self):
        today = self._today_str()
        path = self._usage_path()
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
                if isinstance(data, dict) and data.get("day") == today:
                    return {"day": today, "count": max(0, int(data.get("count", 0)))}
            except Exception:
                pass
        return {"day": today, "count": 0}

    def _refresh_day_unlocked(self, now):
        today = self._today_str(now)
        if self._usage.get("day") != today:
            self._usage = {"day": today, "count": 0}

    def _load_buddy_unlocked(self, buddy_id):
        path = self._history_path(buddy_id)
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
                if isinstance(data, dict):
                    msgs = data.get("messages")
                    if not isinstance(msgs, list):
                        msgs = []
                    conv_id = data.get("conversation_id")
                    if not isinstance(conv_id, str) or not conv_id:
                        conv_id = ""
                    last_ts = float(data.get("last_activity_ts", 0.0) or 0.0)
                    return {
                        "conversation_id": conv_id,
                        "last_activity_ts": last_ts,
                        "messages": msgs[-MAX_HISTORY_MESSAGES:],
                    }
            except Exception:
                pass
        return {"conversation_id": "", "last_activity_ts": 0.0, "messages": []}

    def _save_buddy_unlocked(self, buddy_id, state):
        state["messages"] = state["messages"][-MAX_HISTORY_MESSAGES:]
        _atomic_write_json(self._history_path(buddy_id), state)

    def get_usage(self):
        with self._lock:
            now = self._clock()
            self._refresh_day_unlocked(now)
            return int(self._usage["count"]), self._max_per_day

    def check_and_consume_rate_limit(self):
        """Check per-minute and daily limits.

        Returns (ok, error_code, error_message, turns_today, daily_limit).
        """
        with self._lock:
            now = self._clock()
            self._refresh_day_unlocked(now)
            cutoff = now - 60.0
            self._recent_ts = [ts for ts in self._recent_ts if ts > cutoff]

            if len(self._recent_ts) >= self._max_per_minute:
                return (
                    False,
                    "rate_limited",
                    "Too many messages per minute (limit %d). Please wait a moment."
                    % self._max_per_minute,
                    int(self._usage["count"]),
                    self._max_per_day,
                )
            if int(self._usage["count"]) >= self._max_per_day:
                return (
                    False,
                    "daily_limit",
                    "Daily message limit reached (%d of %d). Try again tomorrow."
                    % (int(self._usage["count"]), self._max_per_day),
                    int(self._usage["count"]),
                    self._max_per_day,
                )

            self._recent_ts.append(now)
            self._usage["count"] = int(self._usage["count"]) + 1
            _atomic_write_json(self._usage_path(), self._usage)
            return (True, None, None, int(self._usage["count"]), self._max_per_day)

    def get_history(self, buddy_id):
        with self._lock:
            st = self._load_buddy_unlocked(buddy_id)
            return list(st["messages"])

    def get_conversation_id(self, buddy_id):
        with self._lock:
            st = self._load_buddy_unlocked(buddy_id)
            return st["conversation_id"]

    def set_conversation_id(self, buddy_id, conversation_id):
        with self._lock:
            st = self._load_buddy_unlocked(buddy_id)
            st["conversation_id"] = str(conversation_id or "")
            st["last_activity_ts"] = float(self._clock())
            self._save_buddy_unlocked(buddy_id, st)

    def begin_user_turn(self, buddy_id, text):
        """Record a user message, rotating conversation after 6 idle hours.

        Returns (conversation_id_to_use, rotated_new_conversation).
        """
        with self._lock:
            now = float(self._clock())
            st = self._load_buddy_unlocked(buddy_id)
            rotated = False
            if (st["conversation_id"] and st["last_activity_ts"] > 0.0
                    and (now - st["last_activity_ts"]) >= self._idle_seconds):
                st["conversation_id"] = ""
                st["messages"].append({
                    "role": "system",
                    "text": "New conversation",
                    "ts": int(now),
                })
                rotated = True

            st["messages"].append({
                "role": "user",
                "text": text,
                "ts": int(now),
            })
            st["last_activity_ts"] = now
            self._save_buddy_unlocked(buddy_id, st)
            return st["conversation_id"], rotated

    def append_assistant_message(self, buddy_id, text, conversation_id=None,
                                 system_note=None):
        with self._lock:
            now = float(self._clock())
            st = self._load_buddy_unlocked(buddy_id)
            if text:
                st["messages"].append({
                    "role": "assistant",
                    "text": text,
                    "ts": int(now),
                })
            if system_note:
                st["messages"].append({
                    "role": "system",
                    "text": str(system_note),
                    "ts": int(now),
                })
            if conversation_id is not None:
                st["conversation_id"] = str(conversation_id)
            st["last_activity_ts"] = now
            self._save_buddy_unlocked(buddy_id, st)

    def reset_buddy(self, buddy_id):
        with self._lock:
            path = self._history_path(buddy_id)
            if os.path.exists(path):
                try:
                    os.remove(path)
                except OSError:
                    pass

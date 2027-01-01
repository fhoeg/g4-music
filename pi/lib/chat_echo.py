# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Minimal example chat backend that echoes user messages (stdlib only).

Used by automated tests and as a reference implementation for developers
adding another AI provider (see docs/developers.md).
"""

import threading
import uuid

import chat_text


class EchoRunner(object):
    """Tiny text-in, text-out backend implementing the g4-chat runner interface."""

    def __init__(self, cfg, log_fn=None, clock=None):
        self._cfg = cfg
        self._log = log_fn or (lambda msg: None)
        self._clock = clock
        self._lock = threading.Lock()
        self._conversations = {}  # conversation_id -> list of user messages
        self._pending_stops = set()
        self._active = set()

    def active_process_count(self):
        with self._lock:
            return len(self._active)

    def clear_pending_stop(self, buddy_id):
        with self._lock:
            self._pending_stops.discard(buddy_id)

    def stop_buddy(self, buddy_id):
        with self._lock:
            self._pending_stops.add(buddy_id)
            return buddy_id in self._active

    def close_buddy(self, buddy_id):
        with self._lock:
            was_active = buddy_id in self._active
            self._active.discard(buddy_id)
            return was_active

    def close_all(self):
        with self._lock:
            self._active.clear()
            self._pending_stops.clear()

    def delete_conversation(self, conversation_id):
        if not conversation_id:
            return False
        with self._lock:
            return self._conversations.pop(conversation_id, None) is not None

    def run_turn(self, buddy, text, conversation_id="",
                 on_delta=None, on_searching=None):
        """Echo `text` synchronously inside ChatService's worker thread."""
        del on_searching
        bid = buddy["id"]
        with self._lock:
            if bid in self._pending_stops:
                self._pending_stops.discard(bid)
                return {
                    "ok": False,
                    "text": "",
                    "conversation_id": conversation_id or "",
                    "error_code": "stopped",
                    "error_message": "Stopped.",
                    "stopped": True,
                }
            self._active.add(bid)

        try:
            conv_id = conversation_id or ("echo-" + uuid.uuid4().hex[:12])
            with self._lock:
                history = self._conversations.setdefault(conv_id, [])
                history.append(text)
                turn_num = len(history)

            reply = chat_text.filter_assistant_text(str(text or "")).strip()
            if not reply:
                reply = "OK"
            if len(reply) > self._cfg.max_answer_chars:
                reply = reply[:self._cfg.max_answer_chars]

            with self._lock:
                if bid in self._pending_stops:
                    self._pending_stops.discard(bid)
                    return {
                        "ok": False,
                        "text": "",
                        "conversation_id": conv_id,
                        "error_code": "stopped",
                        "error_message": "Stopped.",
                        "stopped": True,
                    }

            if on_delta is not None and reply:
                on_delta(reply)

            self._log("echo turn done buddy=%s turn=%d chars=%d"
                      % (bid, turn_num, len(reply)))
            return {
                "ok": True,
                "text": reply,
                "conversation_id": conv_id,
                "error_code": None,
                "error_message": None,
                "stopped": False,
            }
        finally:
            with self._lock:
                self._active.discard(bid)

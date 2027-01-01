# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Core coordinator and event bus for g4-chat HTTP endpoints (stdlib only)."""

import hashlib
import json
import os
import threading
import time
import uuid

import chat_actions
import chat_agy
import chat_config
import chat_echo
import chat_minds
import chat_store
import chat_text

MAX_EVENT_BUFFER = 500


# How long an action stays deliverable after the answer that asked for it.
ACTION_TTL_SECONDS = 30.0


def create_runner(cfg, log_fn=None, clock=None):
    """Instantiate the configured chat backend runner from `cfg.backend`."""
    backend = getattr(cfg, "backend", "agy")
    if backend == "agy":
        return chat_agy.AgyRunner(cfg, log_fn=log_fn, clock=clock)
    if backend == "echo":
        return chat_echo.EchoRunner(cfg, log_fn=log_fn, clock=clock)
    raise chat_config.ChatConfigError("unknown backend: %r" % (backend,))

class ChatService(object):
    """Coordinates buddies, persistent history, agy runner, and long-poll events."""

    def __init__(self, cfg, buddies, store=None, runner=None, log_fn=None, clock=None,
                 mind_store=None):
        self.config = cfg
        self._clock = clock or time.time
        self._log = log_fn or (lambda msg: None)

        self.mind_store = mind_store or chat_minds.MindStore(
            buddies,
            cfg.var_dir,
            cfg.workspace_dir,
            max_minds=cfg.max_minds,
            log_fn=self._log,
        )
        self.store = store or chat_store.ChatStore(
            cfg.var_dir,
            max_per_minute=cfg.max_messages_per_minute,
            max_per_day=cfg.max_messages_per_day,
            conversation_idle_hours=cfg.conversation_idle_hours,
            clock=self._clock,
        )
        self.runner = runner or create_runner(
            cfg, log_fn=self._log, clock=self._clock)

        self._cond = threading.Condition()
        self.boot_id = uuid.uuid4().hex[:12]
        self._seq = 0
        self._events = []  # list of event dicts with monotonically increasing `seq`
        self._thinking = set()  # buddy_ids currently answering
        self._active_threads = {}  # buddy_id -> Thread
        self._turn_gen = {}  # buddy_id -> int (bumped on send and reset)
        self._forget_outdated_conversations()

    def _forget_outdated_conversations(self):
        """A resumed agy conversation keeps the instructions it started with.
        When a Mind's agent file changed (an upgrade), start it afresh; the
        history on screen stays."""
        seen_path = os.path.join(self.config.var_dir, "agent_hashes.json")
        try:
            with open(seen_path, "r", encoding="utf-8") as fh:
                seen = json.load(fh)
        except (OSError, ValueError):
            seen = {}
        dirs = (os.path.join(self.config.workspace_dir, ".agents", "agents"),
                getattr(self.mind_store, "_agents_dir", ""))
        now = {}
        for mind in self.mind_store.list_minds():
            mind_id = mind["id"]
            for folder in dirs:
                try:
                    with open(os.path.join(folder, mind_id + ".md"), "rb") as fh:
                        now[mind_id] = hashlib.sha256(fh.read()).hexdigest()
                    break
                except OSError:
                    continue
        for mind_id, digest in now.items():
            if seen.get(mind_id) != digest and self.store.get_conversation_id(mind_id):
                self.store.set_conversation_id(mind_id, "")
                self._log("instructions changed, new conversation mind=%s" % mind_id)
        try:
            with open(seen_path, "w", encoding="utf-8") as fh:
                json.dump(now, fh)
        except OSError:
            pass

    def close(self):
        self.runner.close_all()

    def _publish(self, buddy_id, etype, **fields):
        return self._publish_many([(buddy_id, etype, fields)])

    def _publish_many(self, items):
        """Append one or more events atomically under `_cond` before waking waiters."""
        with self._cond:
            for buddy_id, etype, fields in items:
                self._seq += 1
                ev = {"seq": self._seq, "buddy": buddy_id, "type": etype}
                ev.update(fields)
                if etype == "action":
                    ev["_at"] = time.monotonic()
                self._events.append(ev)
            if len(self._events) > MAX_EVENT_BUFFER:
                self._events = self._events[-MAX_EVENT_BUFFER:]
            self._cond.notify_all()
            return self._seq

    def current_seq(self):
        with self._cond:
            return self._seq

    def get_buddy(self, buddy_id):
        return self.mind_store.get_mind(buddy_id)

    def _serialize_mind(self, m, thinking_set):
        item = {
            "id": m["id"],
            "name": m["name"],
            "status": m["status"],
            "marble": m["marble"],
            "voice": m["voice"],
            "web_search": bool(m["web_search"]),
            "actions": bool(m.get("actions", False)),
            "thinking": m["id"] in thinking_set,
            "builtin": bool(m.get("builtin", False)),
        }
        if not item["builtin"]:
            item["instructions"] = m.get("instructions", "")
        return item

    def status_payload(self):
        used, limit = self.store.get_usage()
        with self._cond:
            active = sorted(self._thinking)
            seq = self._seq
        return {
            "ok": True,
            "service": "ok",
            "boot_id": self.boot_id,
            "model": self.config.model,
            "turns_today": used,
            "daily_limit": limit,
            "max_minds": self.config.max_minds,
            "voice_installed": False,
            "active_buddies": active,
            "seq": seq,
        }

    def buddies_payload(self):
        with self._cond:
            thinking = set(self._thinking)
        items = [self._serialize_mind(m, thinking) for m in self.mind_store.list_minds()]
        return {"ok": True, "buddies": items, "minds": items}

    def create_mind(self, name, status, instructions, marble, web_search,
                    voice="", actions=False):
        mind, err = self.mind_store.create_mind(
            name, status, instructions, marble, web_search, voice, actions)
        if err is not None:
            return None, err
        self._log("mind created id=%s web_search=%d actions=%d marble=%s"
                  % (mind["id"], 1 if mind["web_search"] else 0,
                     1 if mind.get("actions") else 0, mind["marble"]))
        with self._cond:
            thinking = set(self._thinking)
        return {"ok": True, "mind": self._serialize_mind(mind, thinking)}, None

    def update_mind(self, mind_id, name, status, instructions, marble, web_search,
                    voice="", actions=False):
        with self._cond:
            if mind_id in self._thinking:
                return None, ("busy", "This Mind is still answering. Wait or stop it first.", 409)
        mind, err = self.mind_store.update_mind(
            mind_id, name, status, instructions, marble, web_search, voice, actions)
        if err is not None:
            return None, err
        # Close any idle agy process AND clear the stored conversation ID:
        # real agy binds a resumed --conversation to its original agent, so
        # keeping the old conversation_id would ignore updated instructions and
        # tool settings. Visible chat history in ChatStore is preserved.
        old_conv_id = self.store.get_conversation_id(mind_id)
        self.runner.close_buddy(mind_id)
        if old_conv_id:
            self.store.set_conversation_id(mind_id, "")
            self.runner.delete_conversation(old_conv_id)
        self._log("mind updated id=%s web_search=%d actions=%d marble=%s"
                  % (mind["id"], 1 if mind["web_search"] else 0,
                     1 if mind.get("actions") else 0, mind["marble"]))
        with self._cond:
            thinking = set(self._thinking)
        return {"ok": True, "mind": self._serialize_mind(mind, thinking)}, None

    def run_smoke_check(self):
        """Run an ephemeral agy turn on localhost without touching any user chat.

        Used by setup.sh on 127.0.0.1:8082 only (not exposed through nginx).
        Leaves all history files, conversation IDs, minds, and daily usage
        counters completely untouched.
        """
        smoke_agent = "translator"
        if self.mind_store.get_mind(smoke_agent) is None:
            builtins = [m for m in self.mind_store.list_minds() if m.get("builtin")]
            if not builtins:
                return None, ("smoke_failed", "No built-in agent available.", 500)
            smoke_agent = builtins[0]["agent"]

        smoke_buddy = {
            "id": "_smoke",
            "agent": smoke_agent,
            "web_search": False,
            "workspace_dir": self.config.workspace_dir,
        }
        conv_id = ""
        try:
            res = self.runner.run_turn(smoke_buddy, "Reply with OK.", conversation_id="")
            conv_id = res.get("conversation_id") or ""
        finally:
            self.runner.close_buddy("_smoke")
            if conv_id:
                self.runner.delete_conversation(conv_id)

        if res.get("ok") and str(res.get("text") or "").strip():
            self._log("internal smoke check passed")
            return {"ok": True, "response": res["text"]}, None
        err_code = res.get("error_code") or "smoke_failed"
        err_msg = res.get("error_message") or "Smoke check returned an empty response."
        self._log("internal smoke check failed code=%s" % err_code)
        return None, (err_code, err_msg, 502)

    def delete_mind(self, mind_id):
        if not isinstance(mind_id, str) or not mind_id:
            return None, ("invalid_mind_id", "Invalid Mind identifier.", 400)
        if self.mind_store.is_builtin(mind_id):
            return None, ("builtin_readonly", "Built-in Minds cannot be deleted.", 403)
        if not chat_minds.USER_MIND_ID_RE.match(mind_id):
            return None, ("invalid_mind_id", "Invalid Mind identifier.", 400)
        if self.mind_store.get_mind(mind_id) is None:
            return None, ("unknown_mind", "Unknown Mind.", 404)

        with self._cond:
            self._turn_gen[mind_id] = self._turn_gen.get(mind_id, 0) + 1
            self._thinking.discard(mind_id)
            self._cond.notify_all()

        old_conv_id = self.store.get_conversation_id(mind_id)
        self.runner.stop_buddy(mind_id)
        self.runner.close_buddy(mind_id)
        self.store.reset_buddy(mind_id)
        if old_conv_id:
            self.runner.delete_conversation(old_conv_id)

        ok, err = self.mind_store.delete_mind(mind_id)
        if err is not None or not ok:
            return None, err or ("unknown_mind", "Unknown Mind.", 404)
        self._log("mind deleted id=%s" % mind_id)
        return {"ok": True, "id": mind_id}, None

    def history_payload(self, buddy_id):
        buddy = self.get_buddy(buddy_id)
        if buddy is None:
            return None, ("unknown_buddy", "Unknown buddy.", 400)
        msgs = self.store.get_history(buddy_id)
        with self._cond:
            thinking = buddy_id in self._thinking
            seq = self._seq
        return {
            "ok": True,
            "boot_id": self.boot_id,
            "buddy": buddy_id,
            "thinking": thinking,
            "seq": seq,
            "messages": msgs,
        }, None

    def start_send(self, buddy_id, raw_text, raw_state=None):
        buddy = self.get_buddy(buddy_id)
        if buddy is None:
            return None, ("unknown_buddy", "Unknown buddy.", 400)

        cleaned, err_code, err_msg = chat_text.validate_user_message(
            raw_text, max_chars=self.config.max_message_chars)
        if err_code is not None:
            return None, (err_code, err_msg, 400)

        state_dict, st_code, st_msg = chat_actions.validate_playback_state(raw_state)
        if st_code is not None:
            return None, (st_code, st_msg, 400)
        # Only forward playback state to agy for Minds with actions enabled.
        prompt_text = (
            chat_actions.format_prompt_with_state(cleaned, state_dict)
            if (state_dict and buddy.get("actions"))
            else cleaned
        )

        with self._cond:
            if buddy_id in self._thinking:
                return None, ("busy", "This buddy is still answering.", 409)
            if len(self._thinking) >= self.config.max_active_processes:
                return None, (
                    "busy",
                    "Two chats are already answering. Wait a moment and try again.",
                    409,
                )
            self._thinking.add(buddy_id)

        ok_limit, lim_code, lim_msg, used, daily = self.store.check_and_consume_rate_limit()
        if not ok_limit:
            with self._cond:
                self._thinking.discard(buddy_id)
            return None, (lim_code, lim_msg, 429)

        conv_id, rotated = self.store.begin_user_turn(buddy_id, cleaned)
        self.runner.clear_pending_stop(buddy_id)
        with self._cond:
            my_gen = self._turn_gen.get(buddy_id, 0) + 1
            self._turn_gen[buddy_id] = my_gen
            seq_now = self._seq

        worker = threading.Thread(
            target=self._run_turn_thread,
            args=(buddy, prompt_text, conv_id, my_gen),
            daemon=True,
        )
        with self._cond:
            self._active_threads[buddy_id] = worker
        worker.start()

        return {
            "ok": True,
            "boot_id": self.boot_id,
            "buddy": buddy_id,
            "seq": seq_now,
            "turn_gen": my_gen,
            "new_conversation": rotated,
            "turns_today": used,
            "daily_limit": daily,
        }, None

    def _is_current_turn(self, buddy_id, turn_gen):
        with self._cond:
            return self._turn_gen.get(buddy_id, 0) == turn_gen

    def _run_turn_thread(self, buddy, text, conv_id, turn_gen):
        bid = buddy["id"]
        actions_allowed = bool(buddy.get("actions", False))
        stream_filter = chat_actions.StreamActionFilter()

        def _on_delta(chunk):
            safe = stream_filter.feed(chunk)
            if safe and self._is_current_turn(bid, turn_gen):
                self._publish(bid, "delta", text=safe)

        def _on_searching():
            if self._is_current_turn(bid, turn_gen):
                self._publish(bid, "searching")

        try:
            res = self.runner.run_turn(
                buddy, text, conversation_id=conv_id,
                on_delta=_on_delta, on_searching=_on_searching,
            )
        except Exception as exc:
            self._log("unexpected worker error buddy=%s: %s"
                      % (bid, exc.__class__.__name__))
            res = {
                "ok": False, "text": "", "conversation_id": conv_id,
                "error_code": "internal_error",
                "error_message": "The assistant stopped unexpectedly. Please try again.",
                "stopped": False,
            }

        with self._cond:
            still_current = (self._turn_gen.get(bid, 0) == turn_gen)
            if still_current:
                self._thinking.discard(bid)
            if self._active_threads.get(bid) is threading.current_thread():
                self._active_threads.pop(bid, None)

        # If Start Over (reset) ran during this turn, discard late results completely.
        if not still_current:
            if res.get("conversation_id"):
                self.runner.delete_conversation(res["conversation_id"])
            return

        if res.get("ok"):
            raw_final = res.get("text") or ""
            clean_text, validated_action, action_note = (
                chat_actions.extract_and_validate_action(
                    raw_final, actions_allowed=actions_allowed)
            )
            self.store.append_assistant_message(
                bid,
                clean_text,
                conversation_id=res.get("conversation_id", ""),
                system_note=action_note,
            )
            done_fields = {"text": clean_text, "turn_gen": turn_gen}
            if action_note:
                done_fields["action_note"] = action_note
            batch = [(bid, "done", done_fields)]
            if validated_action is not None:
                self._log("action buddy=%s do=%s" % (bid, validated_action["do"]))
                batch.append((bid, "action", {
                    "action": validated_action,
                    "turn_gen": turn_gen,
                }))
            self._publish_many(batch)
        elif res.get("stopped"):
            raw_partial = (res.get("text") or "").strip()
            clean_partial, _, _ = chat_actions.extract_and_validate_action(
                raw_partial, actions_allowed=False)
            if clean_partial:
                self.store.append_assistant_message(
                    bid, clean_partial, conversation_id=res.get("conversation_id", ""))
            self._publish(bid, "done", text=clean_partial, stopped=True)
        else:
            if res.get("error_code") == "forbidden_tool":
                self.store.set_conversation_id(bid, "")
            elif res.get("conversation_id"):
                self.store.set_conversation_id(bid, res["conversation_id"])
            self._publish(
                bid, "error",
                code=str(res.get("error_code") or "error"),
                message=str(res.get("error_message") or "Assistant error."),
            )

    def wait_events(self, since_seq, timeout=None):
        """Long-poll until events with seq > since_seq arrive or timeout expires."""
        wait_s = self.config.wait_timeout_seconds if timeout is None else float(timeout)
        wait_s = max(0.0, min(wait_s, 15.0))
        deadline = time.monotonic() + wait_s

        with self._cond:
            while True:
                pending = []
                for ev in self._events:
                    if ev["seq"] <= since_seq:
                        continue
                    # Never deliver a stale action from an earlier turn once a
                    # newer turn or reset has started for that buddy.
                    if ev.get("type") == "action":
                        ev_gen = ev.get("turn_gen")
                        cur_gen = self._turn_gen.get(ev.get("buddy"), 0)
                        if ev_gen is not None and ev_gen < cur_gen:
                            continue
                        # A client that was asleep or cut off must not run
                        # a "skip" from minutes ago.
                        if time.monotonic() - ev["_at"] > ACTION_TTL_SECONDS:
                            continue
                    pending.append(dict((k, v) for k, v in ev.items()
                                        if k != "_at"))
                if pending:
                    return {"ok": True, "boot_id": self.boot_id, "seq": self._seq, "events": pending}
                remaining = deadline - time.monotonic()
                if remaining <= 0.0:
                    return {"ok": True, "boot_id": self.boot_id, "seq": self._seq, "events": []}
                self._cond.wait(timeout=remaining)

    def stop_buddy(self, buddy_id):
        if self.get_buddy(buddy_id) is None:
            return None, ("unknown_buddy", "Unknown buddy.", 400)
        with self._cond:
            was_thinking = buddy_id in self._thinking
        stopped = self.runner.stop_buddy(buddy_id)
        return {"ok": True, "buddy": buddy_id, "stopped": bool(stopped or was_thinking)}, None

    def reset_buddy(self, buddy_id):
        if self.get_buddy(buddy_id) is None:
            return None, ("unknown_buddy", "Unknown buddy.", 400)
        with self._cond:
            self._turn_gen[buddy_id] = self._turn_gen.get(buddy_id, 0) + 1
            self._thinking.discard(buddy_id)
            self._cond.notify_all()
        old_conv_id = self.store.get_conversation_id(buddy_id)
        self.runner.stop_buddy(buddy_id)
        self.runner.close_buddy(buddy_id)
        self.store.reset_buddy(buddy_id)
        if old_conv_id:
            self.runner.delete_conversation(old_conv_id)
        self._log("reset buddy=%s" % buddy_id)
        return {"ok": True, "buddy": buddy_id}, None

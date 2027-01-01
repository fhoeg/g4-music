# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Persistent agy subprocess runner with Layer 3 tool-event enforcement (stdlib only).

Matches the real Antigravity CLI (agy 1.6+) stream-json protocol:
- Command:
    agy --print= --input-format stream-json --output-format stream-json
        --agent <buddy> --settings <root-owned file>
        --disable-slash-commands --model <config> [--conversation <id>]
- Input (stdin NDJSON):
    {"event": "user", "message": {"role": "user", "content": "<text>"}}
- Output (stdout NDJSON):
    {"event": "init", "conversation_id": "...", "init": {...}}
    {"event": "step_update", "step_update": {
        "step_type": "tool", "state": "ACTIVE"|"DONE", "tool_name": "..."}}
    {"event": "step_update", "step_update": {
        "step_type": "agent_response", "state": "ACTIVE"|"DONE", "text_delta": "..."}}
    {"event": "result", "result": {
        "conversation_id": "...", "status": "SUCCESS"|..., "response": "...", "error": ...}}
    {"event": "error", "error": ...}

Security invariants:
- Layer 3 watcher kills the agy process immediately on any step_update with
  step_type == "tool" (state ACTIVE or any state) whose tool_name is not an
  allowed search_web for that buddy.
- Never logs user message text or assistant reply text.
"""

import json
import os
import queue
import re
import subprocess
import threading
import time

import chat_text

_CONV_ID_RE = re.compile(r"\A[A-Za-z0-9._-]{4,120}\Z")
_QUOTA_RE = re.compile(
    r"(quota|rate\s*limit|resource_exhausted|too\s+many\s+requests|"
    r"weekly\s+limit|limit\s+reached|429|capacity\s+exhausted)",
    re.IGNORECASE,
)


def is_google_limit_message(text):
    """True when an error string from agy indicates Google's quota/rate limit."""
    return bool(text and _QUOTA_RE.search(str(text)))


def build_agy_command(cfg, buddy, conversation_id=""):
    """Build the locked argv list for running agy 1.6+ for `buddy`."""
    cmd = [
        cfg.agy_bin,
        "--print=",
        "--input-format", "stream-json",
        "--output-format", "stream-json",
        "--agent", buddy["agent"],
        "--settings", cfg.settings_path,
        "--disable-slash-commands",
        "--model", cfg.model,
    ]
    if conversation_id:
        cmd.extend(["--conversation", conversation_id])
    return cmd


def _clean_error_text(err_val):
    if err_val is None:
        return ""
    if isinstance(err_val, dict):
        return str(err_val.get("message") or err_val.get("code") or err_val)
    return str(err_val)


def parse_agy_event(evt):
    """Parse one decoded JSON event from agy 1.6+ stream-json output.

    Returns a normalized dict with keys:
      kind: "init" | "tool" | "delta" | "result" | "error" | "ignore"
      conversation_id: str (if present)
      tool_name: str (for kind == "tool")
      state: str (for kind == "tool" / "delta")
      text: str (for kind == "delta" / "result")
      ok: bool (for kind == "result")
      error: str (for kind == "result" / "error")
      input_tokens: int or None
      output_tokens: int or None
    """
    if not isinstance(evt, dict):
        return {"kind": "ignore", "conversation_id": ""}

    ev_name = str(evt.get("event") or "").lower()

    if ev_name == "init":
        init_obj = evt.get("init") if isinstance(evt.get("init"), dict) else {}
        conv = evt.get("conversation_id") or init_obj.get("conversation_id") or ""
        return {
            "kind": "init",
            "conversation_id": str(conv).strip() if isinstance(conv, str) else "",
        }

    if ev_name == "step_update":
        su = evt.get("step_update")
        if not isinstance(su, dict):
            return {"kind": "ignore", "conversation_id": ""}
        conv = su.get("conversation_id") or evt.get("conversation_id") or ""
        conv_str = str(conv).strip() if isinstance(conv, str) else ""
        step_type = str(su.get("step_type") or "").lower()
        state = str(su.get("state") or "").upper()

        # Any tool step (must catch immediately on ACTIVE!)
        tool_info = su.get("tool_info") if isinstance(su.get("tool_info"), dict) else {}
        if step_type == "tool" or su.get("tool_name") or tool_info.get("name"):
            tname = su.get("tool_name") or tool_info.get("name") or "unknown_tool"
            return {
                "kind": "tool",
                "conversation_id": conv_str,
                "tool_name": str(tname).strip() or "unknown_tool",
                "state": state,
            }

        if step_type == "agent_response":
            delta = su.get("text_delta")
            if isinstance(delta, str) and delta:
                return {
                    "kind": "delta",
                    "conversation_id": conv_str,
                    "state": state,
                    "text": delta,
                }
        return {"kind": "ignore", "conversation_id": conv_str}

    if ev_name == "result":
        res = evt.get("result")
        if not isinstance(res, dict):
            return {
                "kind": "result",
                "conversation_id": str(evt.get("conversation_id") or "").strip(),
                "ok": False,
                "text": "",
                "error": "Malformed result event from agy.",
                "input_tokens": None,
                "output_tokens": None,
            }
        conv = res.get("conversation_id") or evt.get("conversation_id") or ""
        conv_str = str(conv).strip() if isinstance(conv, str) else ""
        status = str(res.get("status") or "").upper()
        err_txt = _clean_error_text(res.get("error")).strip()
        resp_txt = res.get("response") if isinstance(res.get("response"), str) else ""
        usage = res.get("usage") if isinstance(res.get("usage"), dict) else {}
        in_tok = usage.get("input_tokens") if isinstance(usage.get("input_tokens"), int) else None
        out_tok = usage.get("output_tokens") if isinstance(usage.get("output_tokens"), int) else None

        ok = (status == "SUCCESS") and (not err_txt)
        if not ok and not err_txt:
            err_txt = "Assistant finished with status %s." % (status or "UNKNOWN")
        return {
            "kind": "result",
            "conversation_id": conv_str,
            "ok": ok,
            "text": resp_txt,
            "error": err_txt,
            "input_tokens": in_tok,
            "output_tokens": out_tok,
        }

    if ev_name == "error" or evt.get("error"):
        err_txt = _clean_error_text(evt.get("error") or evt.get("message")).strip()
        return {
            "kind": "error",
            "conversation_id": str(evt.get("conversation_id") or "").strip(),
            "error": err_txt or "Assistant error.",
        }

    return {"kind": "ignore", "conversation_id": ""}


class _ManagedProcess(object):
    """One persistent agy subprocess tied to a buddy."""

    def __init__(self, buddy_id, proc, conv_id, now):
        self.buddy_id = buddy_id
        self.proc = proc
        self.conversation_id = conv_id or ""
        self.last_used = now
        self.busy = False
        self.stop_requested = False
        self.stdout_queue = queue.Queue()
        self.stderr_chunks = []
        self._stderr_len = 0
        self._stdout_thread = threading.Thread(
            target=self._read_stdout, daemon=True)
        self._stderr_thread = threading.Thread(
            target=self._read_stderr, daemon=True)
        self._stdout_thread.start()
        self._stderr_thread.start()

    def _read_stdout(self):
        try:
            for line in self.proc.stdout:
                self.stdout_queue.put(line)
        except Exception:
            pass
        finally:
            self.stdout_queue.put(None)

    def _read_stderr(self):
        try:
            for line in self.proc.stderr:
                if self._stderr_len < 4096:
                    self.stderr_chunks.append(line)
                    self._stderr_len += len(line)
        except Exception:
            pass

    def stderr_summary(self):
        return "".join(self.stderr_chunks).strip()

    def is_alive(self):
        return self.proc.poll() is None

    def kill(self):
        self.stop_requested = True
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
        except Exception:
            pass
        try:
            self.proc.terminate()
        except Exception:
            pass
        try:
            self.proc.wait(timeout=1.5)
        except Exception:
            try:
                self.proc.kill()
            except Exception:
                pass
            try:
                self.proc.wait(timeout=1.5)
            except Exception:
                pass
        self._stdout_thread.join(timeout=1.0)
        self._stderr_thread.join(timeout=1.0)
        for stream in (self.proc.stdout, self.proc.stderr):
            try:
                if stream and not stream.closed:
                    stream.close()
            except Exception:
                pass


class AgyRunner(object):
    """Manages up to `max_active_processes` persistent agy processes."""

    def __init__(self, cfg, log_fn=None, clock=None):
        self._cfg = cfg
        self._log = log_fn or (lambda msg: None)
        self._clock = clock or time.time
        self._lock = threading.Lock()
        self._procs = {}  # buddy_id -> _ManagedProcess
        self._pending_stops = set()  # buddy_ids stopped while spawning
        self._closed = False
        self._reaper = threading.Thread(target=self._reap_loop, daemon=True)
        self._reaper.start()

    def _reap_loop(self):
        while not self._closed:
            time.sleep(5.0)
            self.reap_idle()

    def reap_idle(self):
        now = self._clock()
        to_kill = []
        with self._lock:
            for bid, mp in list(self._procs.items()):
                if not mp.busy and (
                    not mp.is_alive()
                    or (now - mp.last_used) >= self._cfg.process_idle_seconds
                ):
                    to_kill.append(self._procs.pop(bid))
        for mp in to_kill:
            self._log("closing idle agy process buddy=%s" % mp.buddy_id)
            mp.kill()

    def close_all(self):
        self._closed = True
        with self._lock:
            procs = list(self._procs.values())
            self._procs.clear()
        for mp in procs:
            mp.kill()

    def close_buddy(self, buddy_id):
        with self._lock:
            mp = self._procs.pop(buddy_id, None)
        if mp is not None:
            mp.kill()
            return True
        return False

    def stop_buddy(self, buddy_id):
        """Abort any active turn for `buddy_id` by terminating its process."""
        with self._lock:
            self._pending_stops.add(buddy_id)
            mp = self._procs.get(buddy_id)
            if mp is None:
                return False
            mp.stop_requested = True
            was_busy = mp.busy
            self._procs.pop(buddy_id, None)
        mp.kill()
        return was_busy

    def clear_pending_stop(self, buddy_id):
        with self._lock:
            self._pending_stops.discard(buddy_id)

    def delete_conversation(self, conversation_id):
        """Best-effort delete a saved agy transcript under ~/.gemini on Start Over."""
        if not conversation_id or not _CONV_ID_RE.match(conversation_id):
            return False
        env = {
            "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
            "HOME": os.environ.get("HOME", "/home/g4chat"),
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "1",
        }
        cwd = self._cfg.workspace_dir if os.path.isdir(self._cfg.workspace_dir) else None
        try:
            proc = subprocess.run(
                [self._cfg.agy_bin, "conversations", "clean", "--yes", conversation_id],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=10.0,
                env=env,
                cwd=cwd,
            )
            return proc.returncode == 0
        except Exception:
            return False

    def active_process_count(self):
        with self._lock:
            return len(self._procs)

    def _spawn_process(self, buddy, conversation_id):
        cmd = build_agy_command(self._cfg, buddy, conversation_id=conversation_id)
        env = {
            "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
            "HOME": os.environ.get("HOME", "/home/g4chat"),
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "1",
        }
        cwd = buddy.get("workspace_dir") or self._cfg.workspace_dir
        if not cwd or not os.path.isdir(cwd):
            cwd = None
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            bufsize=1,
            env=env,
            cwd=cwd,
        )
        return _ManagedProcess(buddy["id"], proc, conversation_id, self._clock())

    def _acquire_process(self, buddy, conversation_id):
        bid = buddy["id"]
        evict = None
        with self._lock:
            if bid in self._pending_stops:
                self._pending_stops.discard(bid)
                return None, "stopped"
            mp = self._procs.get(bid)
            if mp is not None:
                if mp.busy:
                    return None, "busy"
                if not mp.is_alive() or (not conversation_id and mp.conversation_id):
                    evict = self._procs.pop(bid)
                    mp = None
                else:
                    mp.busy = True
                    mp.stop_requested = False
                    mp.last_used = self._clock()
                    return mp, None

            if len(self._procs) >= self._cfg.max_active_processes:
                idle_candidates = [p for p in self._procs.values() if not p.busy]
                if not idle_candidates:
                    return None, "too_many_active"
                idle_candidates.sort(key=lambda p: p.last_used)
                victim = idle_candidates[0]
                self._procs.pop(victim.buddy_id, None)
                if evict is not None:
                    evict.kill()
                evict = victim

        if evict is not None:
            evict.kill()

        try:
            new_mp = self._spawn_process(buddy, conversation_id)
        except OSError as exc:
            self._log("failed to start agy for buddy=%s: %s"
                      % (bid, exc.__class__.__name__))
            return None, "spawn_failed"

        with self._lock:
            if bid in self._pending_stops:
                self._pending_stops.discard(bid)
                new_mp.kill()
                return None, "stopped"
            if bid in self._procs and self._procs[bid].busy:
                new_mp.kill()
                return None, "busy"
            new_mp.busy = True
            self._procs[bid] = new_mp
            return new_mp, None

    def run_turn(self, buddy, text, conversation_id="",
                 on_delta=None, on_searching=None):
        """Run one streaming turn synchronously (called from a worker thread).

        Returns dict:
          ok (bool), text (str), conversation_id (str),
          error_code (str or None), error_message (str or None),
          stopped (bool)
        """
        bid = buddy["id"]
        mp, acq_err = self._acquire_process(buddy, conversation_id)
        if acq_err == "stopped":
            return {
                "ok": False, "text": "", "conversation_id": conversation_id,
                "error_code": "stopped", "error_message": "Stopped.",
                "stopped": True,
            }
        if acq_err == "busy":
            return {
                "ok": False, "text": "", "conversation_id": conversation_id,
                "error_code": "busy", "error_message": "This buddy is still answering.",
                "stopped": False,
            }
        if acq_err == "too_many_active":
            return {
                "ok": False, "text": "", "conversation_id": conversation_id,
                "error_code": "busy",
                "error_message": "Two chats are already answering. Wait a moment and try again.",
                "stopped": False,
            }
        if acq_err is not None or mp is None:
            return {
                "ok": False, "text": "", "conversation_id": conversation_id,
                "error_code": "unavailable",
                "error_message": "Could not start the chat assistant on the Pi.",
                "stopped": False,
            }

        start_mono = time.monotonic()
        deadline = start_mono + self._cfg.answer_timeout_seconds
        conv_id = mp.conversation_id or conversation_id
        collected = []
        collected_len = 0
        truncated = False
        kill_after = False
        clear_conv = False

        try:
            payload = json.dumps({
                "event": "user",
                "message": {
                    "role": "user",
                    "content": text,
                },
            }, ensure_ascii=False) + "\n"
            try:
                mp.proc.stdin.write(payload)
                mp.proc.stdin.flush()
            except OSError:
                kill_after = True
                return {
                    "ok": False, "text": "", "conversation_id": conv_id,
                    "error_code": "crash",
                    "error_message": "The assistant stopped unexpectedly. Please try again.",
                    "stopped": mp.stop_requested,
                }

            while True:
                if mp.stop_requested:
                    kill_after = True
                    return {
                        "ok": False, "text": "".join(collected),
                        "conversation_id": conv_id,
                        "error_code": "stopped",
                        "error_message": "Stopped.",
                        "stopped": True,
                    }

                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    kill_after = True
                    self._log("turn timeout buddy=%s" % bid)
                    return {
                        "ok": False, "text": "".join(collected),
                        "conversation_id": conv_id,
                        "error_code": "timeout",
                        "error_message": "The assistant took too long to answer. Please try again.",
                        "stopped": False,
                    }

                try:
                    raw_line = mp.stdout_queue.get(timeout=min(0.25, remaining))
                except queue.Empty:
                    continue

                if raw_line is None:
                    kill_after = True
                    if mp.stop_requested:
                        return {
                            "ok": False, "text": "".join(collected),
                            "conversation_id": conv_id,
                            "error_code": "stopped",
                            "error_message": "Stopped.",
                            "stopped": True,
                        }
                    stderr_txt = mp.stderr_summary()
                    if is_google_limit_message(stderr_txt):
                        self._log("google limit detected via stderr buddy=%s" % bid)
                        return {
                            "ok": False, "text": "", "conversation_id": conv_id,
                            "error_code": "google_limit",
                            "error_message": "Google's Gemini limit has been reached. Please try again later.",
                            "stopped": False,
                        }
                    self._log("agy exited unexpectedly buddy=%s rc=%s"
                              % (bid, mp.proc.poll()))
                    return {
                        "ok": False, "text": "".join(collected),
                        "conversation_id": conv_id,
                        "error_code": "crash",
                        "error_message": "The assistant stopped unexpectedly. Please try again.",
                        "stopped": False,
                    }

                line = raw_line.strip()
                if not line:
                    continue
                try:
                    evt = json.loads(line)
                except ValueError:
                    continue

                parsed = parse_agy_event(evt)
                p_conv = parsed.get("conversation_id")
                if p_conv:
                    conv_id = p_conv
                    mp.conversation_id = p_conv

                kind = parsed["kind"]

                # A killed agy still sends a failed result: that is our own
                # Stop, not an error, and the partial text is worth keeping.
                if mp.stop_requested and kind in ("error", "result"):
                    kill_after = True
                    return {
                        "ok": False, "text": "".join(collected),
                        "conversation_id": conv_id,
                        "error_code": "stopped",
                        "error_message": "Stopped.",
                        "stopped": True,
                    }

                if kind == "tool":
                    tool_name = parsed["tool_name"]
                    state = parsed.get("state", "")
                    if tool_name == "search_web" and buddy.get("web_search"):
                        if state != "DONE":
                            self._log("buddy=%s tool=search_web state=%s" % (bid, state or "ACTIVE"))
                            if on_searching is not None:
                                on_searching()
                    else:
                        # Layer 3 enforcement: kill immediately on ACTIVE (or any state)
                        self._log("BLOCKED forbidden tool=%s state=%s buddy=%s"
                                  % (tool_name, state or "?", bid))
                        kill_after = True
                        clear_conv = True
                        return {
                            "ok": False, "text": "", "conversation_id": "",
                            "error_code": "forbidden_tool",
                            "error_message": "Blocked a forbidden tool request. The assistant was stopped.",
                            "stopped": False,
                        }
                    continue

                if kind == "delta":
                    chunk = parsed.get("text") or ""
                    if chunk and not truncated:
                        cleaned = chat_text.filter_assistant_text(chunk)
                        if cleaned:
                            room = self._cfg.max_answer_chars - collected_len
                            if room <= 0:
                                truncated = True
                            else:
                                if len(cleaned) > room:
                                    cleaned = cleaned[:room]
                                    truncated = True
                                collected.append(cleaned)
                                collected_len += len(cleaned)
                                if on_delta is not None:
                                    on_delta(cleaned)
                    continue

                if kind == "error":
                    err_msg = parsed.get("error") or ""
                    kill_after = True
                    if is_google_limit_message(err_msg) or is_google_limit_message(mp.stderr_summary()):
                        self._log("google limit buddy=%s" % bid)
                        return {
                            "ok": False, "text": "", "conversation_id": conv_id,
                            "error_code": "google_limit",
                            "error_message": "Google's Gemini limit has been reached. Please try again later.",
                            "stopped": False,
                        }
                    self._log("stream error buddy=%s" % bid)
                    return {
                        "ok": False, "text": "".join(collected),
                        "conversation_id": conv_id,
                        "error_code": "assistant_error",
                        "error_message": "The assistant could not answer. Please try again.",
                        "stopped": False,
                    }

                if kind == "result":
                    if not parsed["ok"]:
                        err_msg = parsed.get("error") or ""
                        if is_google_limit_message(err_msg) or is_google_limit_message(mp.stderr_summary()):
                            self._log("google limit buddy=%s" % bid)
                            return {
                                "ok": False, "text": "", "conversation_id": conv_id,
                                "error_code": "google_limit",
                                "error_message": "Google's Gemini limit has been reached. Please try again later.",
                                "stopped": False,
                            }
                        self._log("turn error buddy=%s" % bid)
                        return {
                            "ok": False, "text": "".join(collected),
                            "conversation_id": conv_id,
                            "error_code": "assistant_error",
                            "error_message": "The assistant could not answer. Please try again.",
                            "stopped": False,
                        }

                    resp_txt = parsed.get("text") or ""
                    if resp_txt and not collected:
                        cleaned = chat_text.filter_assistant_text(resp_txt)
                        if len(cleaned) > self._cfg.max_answer_chars:
                            cleaned = cleaned[:self._cfg.max_answer_chars]
                        if cleaned:
                            collected.append(cleaned)
                            collected_len += len(cleaned)
                            if on_delta is not None:
                                on_delta(cleaned)

                    elapsed = time.monotonic() - start_mono
                    tok_note = ""
                    if parsed.get("input_tokens") is not None:
                        tok_note = " in_tok=%d out_tok=%s" % (
                            parsed["input_tokens"],
                            parsed.get("output_tokens") if parsed.get("output_tokens") is not None else "?",
                        )
                    self._log("turn done buddy=%s chars=%d took=%.2fs%s"
                              % (bid, collected_len, elapsed, tok_note))
                    return {
                        "ok": True,
                        "text": "".join(collected).strip(),
                        "conversation_id": conv_id,
                        "error_code": None,
                        "error_message": None,
                        "stopped": False,
                    }
        finally:
            if kill_after:
                with self._lock:
                    if self._procs.get(bid) is mp:
                        self._procs.pop(bid, None)
                mp.kill()
                if clear_conv:
                    mp.conversation_id = ""
            else:
                with self._lock:
                    mp.busy = False
                    mp.last_used = self._clock()

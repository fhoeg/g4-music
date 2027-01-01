# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Server-side storage, validation, and safe agent template rendering for Minds.

Built-in minds (G4, DJ, Translator) live in root-owned /opt/g4music/etc/chat/
and cannot be edited or deleted. User-created minds live under /var/lib/g4chat/
(minds.json + workspace/.agents/agents/<id>.md) so g4-chat works under
systemd ProtectSystem=strict while keeping the same agy lock guarantees:
- Server-generated IDs only (m_<8hex>), never client paths
- Fixed frontmatter with zero user-supplied fields
- tools is strictly [] or [search_web]
- User instructions go into the Markdown body only with --- delimiters neutralized
"""

import json
import os
import re
import secrets
import threading
import time

import chat_actions

MARBLE_COLOURS = (
    "blue", "amber", "green", "red", "violet", "teal", "gold", "silver",
)
VALID_MARBLES = tuple(
    "%s%d" % (c, i) for c in MARBLE_COLOURS for i in range(3)
)
VALID_MARBLES_SET = frozenset(VALID_MARBLES)

DEFAULT_MARBLES = {
    "g4": "blue2",
    "dj": "amber2",
    "translator": "green2",
}

USER_MIND_ID_RE = re.compile(r"\Am_[0-9a-f]{8}\Z")
_VOICE_RE = re.compile(r"\A[A-Za-z0-9._ -]{0,120}\Z")
_FENCE_DELIM_RE = re.compile(r"(?m)^([ \t]*)(-{3,}|\.{3,})([ \t]*)$")

MAX_NAME_CHARS = 40
MAX_STATUS_CHARS = 80
MAX_INSTRUCTIONS_CHARS = 2000


def _strip_controls(text, allow_newlines=False):
    if not isinstance(text, str):
        return ""
    s = text.replace("\r\n", "\n").replace("\r", "\n")
    out = []
    for ch in s:
        code = ord(ch)
        if allow_newlines and ch in ("\n", "\t"):
            out.append(ch)
        elif (code >= 0x20 and code != 0x7F
              and not (0x80 <= code <= 0x9F)
              and not (0xD800 <= code <= 0xDFFF)
              and code not in (0xFFFE, 0xFFFF)):
            out.append(ch)
    return "".join(out)


def parse_bool_param(value):
    if isinstance(value, bool):
        return value
    s = str(value or "").strip().lower()
    if s in ("1", "true", "yes", "on"):
        return True
    if s in ("0", "false", "no", "off", ""):
        return False
    return None


def validate_mind_fields(name, status, instructions, marble, web_search,
                         voice="", actions=False):
    """Validate user-supplied Mind fields.

    Returns (cleaned_dict, error_code, error_message).
    """
    if not isinstance(name, str):
        return None, "invalid_name", "Mind name is required."
    clean_name = _strip_controls(name, allow_newlines=False).strip()
    if not clean_name:
        return None, "invalid_name", "Mind name must not be empty."
    if len(clean_name) > MAX_NAME_CHARS:
        return None, "invalid_name", (
            "Mind name is too long (maximum %d characters)." % MAX_NAME_CHARS
        )

    if status is None:
        status = ""
    if not isinstance(status, str):
        return None, "invalid_status", "Short description must be text."
    clean_status = _strip_controls(status, allow_newlines=False).strip()
    if len(clean_status) > MAX_STATUS_CHARS:
        return None, "invalid_status", (
            "Short description is too long (maximum %d characters)." % MAX_STATUS_CHARS
        )

    if not isinstance(instructions, str):
        return None, "invalid_instructions", "Instructions are required."
    raw_instr = instructions.replace("\r\n", "\n").replace("\r", "\n")
    if len(raw_instr) > MAX_INSTRUCTIONS_CHARS:
        return None, "invalid_instructions", (
            "Instructions are too long (maximum %d characters)." % MAX_INSTRUCTIONS_CHARS
        )
    clean_instr = _strip_controls(raw_instr, allow_newlines=True).strip()
    if not clean_instr:
        return None, "invalid_instructions", "Instructions must not be empty."
    if len(clean_instr) > MAX_INSTRUCTIONS_CHARS:
        return None, "invalid_instructions", (
            "Instructions are too long (maximum %d characters)." % MAX_INSTRUCTIONS_CHARS
        )

    marble_str = str(marble or "").strip()
    if not marble_str:
        marble_str = "blue2"
    if marble_str not in VALID_MARBLES_SET:
        return None, "invalid_marble", "Unknown marble choice."

    ws_bool = parse_bool_param(web_search)
    if ws_bool is None:
        return None, "invalid_web_search", "Invalid web_search flag."

    actions_bool = parse_bool_param(actions)
    if actions_bool is None:
        return None, "invalid_actions", "Invalid actions flag."

    voice_str = _strip_controls(str(voice or ""), allow_newlines=False).strip()
    if not _VOICE_RE.match(voice_str):
        return None, "invalid_voice", "Invalid voice identifier."

    return {
        "name": clean_name,
        "status": clean_status,
        "instructions": clean_instr,
        "marble": marble_str,
        "web_search": ws_bool,
        "actions": actions_bool,
        "voice": voice_str,
    }, None, None


def _neutralize_body_text(text):
    """Ensure body text can never re-open YAML frontmatter delimiters."""
    s = _strip_controls(text, allow_newlines=True)
    # Neutralize standalone --- or ... delimiter lines so no parser mistakes them
    # for a second frontmatter fence.
    def _repl(match):
        indent, dashes, trail = match.groups()
        ch = "-" if dashes.startswith("-") else "."
        return "%s%s%s" % (indent, " ".join([ch] * 3), trail)
    return _FENCE_DELIM_RE.sub(_repl, s).strip()


def render_mind_agent_md(mind):
    """Render a locked-down agy agent Markdown file from a fixed template.

    Security guarantees:
    - Frontmatter contains ZERO user-supplied fields (`name` is server ID only).
    - `excludeDefaultComponents: true` is always set.
    - `tools` is strictly `[]` or `[search_web]`.
    - User name and instructions appear ONLY in the body after the closing `---`.
    """
    mind_id = mind["id"]
    if not USER_MIND_ID_RE.match(mind_id):
        raise ValueError("invalid user mind id: %r" % mind_id)

    web_search = bool(mind.get("web_search", False))
    actions_allowed = bool(mind.get("actions", False))
    tools_block = "tools:\n  - search_web" if web_search else "tools: []"
    safe_name = _neutralize_body_text(mind["name"]).replace("\n", " ")
    safe_instr = _neutralize_body_text(mind["instructions"])

    if web_search:
        tool_rule = (
            "You may use search_web when current facts help answer the question. "
            "Never attempt to run shell commands, read or write files, open URLs, "
            "or use any tool other than search_web."
        )
    else:
        tool_rule = (
            "You have no tools. Never attempt to run commands, read or write files, "
            "search the web, or open URLs."
        )

    if actions_allowed:
        actions_section = "\n\n" + chat_actions.ACTIONS_PROMPT_RULES
    else:
        actions_section = "\n" + chat_actions.NO_ACTIONS_PROMPT_RULES

    return (
        "---\n"
        "name: %s\n"
        "description: Custom G4 Chat mind\n"
        "excludeDefaultComponents: true\n"
        "%s\n"
        "---\n"
        "You are %s, an assistant talking with the user on a PowerPC Mac running "
        "Mac OS X 10.4 Tiger.\n"
        "\n"
        "Rules:\n"
        "- Reply in clear plain text only. Never use Markdown formatting "
        "(no asterisks, no hash headings, no backticks, no code fences) and "
        "never use emoji, because Tiger cannot display them.\n"
        "- %s%s\n"
        "\n"
        "Custom instructions:\n"
        "%s\n"
    ) % (mind_id, tools_block, safe_name, tool_rule, actions_section, safe_instr)


def verify_agent_frontmatter(md_text):
    """Verify an agent Markdown file has locked frontmatter (used by tests & g4-verify).

    Returns (ok, reason).
    """
    lines = md_text.replace("\r\n", "\n").splitlines()
    if len(lines) < 4 or lines[0].strip() != "---":
        return False, "missing opening frontmatter delimiter"
    end_idx = None
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            end_idx = i
            break
    if end_idx is None:
        return False, "missing closing frontmatter delimiter"

    fm_lines = lines[1:end_idx]
    allowed_keys = {"name", "description", "excludeDefaultComponents", "tools"}
    seen_exclude = False
    in_tools = False
    tools = []

    for raw in fm_lines:
        stripped = raw.strip()
        if not stripped:
            continue
        if in_tools and stripped.startswith("- "):
            tools.append(stripped[2:].strip())
            continue
        in_tools = False
        if ":" not in raw:
            return False, "unexpected frontmatter line"
        k, v = raw.split(":", 1)
        key = k.strip()
        val = v.strip()
        if key not in allowed_keys:
            return False, "forbidden frontmatter key: %s" % key
        if key == "excludeDefaultComponents":
            if val != "true":
                return False, "excludeDefaultComponents is not true"
            seen_exclude = True
        elif key == "tools":
            if val == "[]":
                tools = []
            elif val == "":
                in_tools = True
            elif val == "[search_web]":
                tools = ["search_web"]
            else:
                return False, "unexpected inline tools value: %s" % val

    if not seen_exclude:
        return False, "missing excludeDefaultComponents: true"
    for t in tools:
        if t != "search_web":
            return False, "forbidden tool in frontmatter: %s" % t
    return True, "ok"


def _atomic_write_bytes(path, data, mode=0o600):
    parent = os.path.dirname(path)
    if parent and not os.path.isdir(parent):
        os.makedirs(parent, mode=0o700, exist_ok=True)
    tmp = "%s.tmp.%d.%d" % (path, os.getpid(), threading.get_ident())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


class MindStore(object):
    """Thread-safe catalog of built-in + persistent user-created Minds."""

    def __init__(self, builtin_minds, var_dir, builtin_workspace_dir, max_minds=12,
                 log_fn=None):
        self._lock = threading.Lock()
        self._log = log_fn or (lambda msg: None)
        self._var_dir = var_dir
        self._builtin_workspace = builtin_workspace_dir
        self._user_workspace = os.path.join(var_dir, "workspace")
        self._agents_dir = os.path.join(self._user_workspace, ".agents", "agents")
        self._minds_path = os.path.join(var_dir, "minds.json")
        self._max_minds = int(max_minds)
        self._loaded_clean = True
        self._minds_corrupt_in_place = False
        self._damaged_backup_path = None

        self._builtins = []
        self._builtin_ids = set()
        for b in builtin_minds:
            item = dict(b)
            item["builtin"] = True
            item["actions"] = bool(item.get("actions", False))
            item["marble"] = item.get("marble") or DEFAULT_MARBLES.get(item["id"], "blue2")
            if item["marble"] not in VALID_MARBLES_SET:
                item["marble"] = "blue2"
            item["workspace_dir"] = self._builtin_workspace
            item["instructions"] = ""
            self._builtins.append(item)
            self._builtin_ids.add(item["id"])

        os.makedirs(self._var_dir, mode=0o700, exist_ok=True)
        os.makedirs(self._agents_dir, mode=0o700, exist_ok=True)
        self._user_minds, self._loaded_clean = self._load_user_minds_unlocked()
        self._sync_agent_files_unlocked(prune_orphans=self._loaded_clean)

    @property
    def user_workspace_dir(self):
        return self._user_workspace

    @property
    def user_agents_dir(self):
        return self._agents_dir

    @property
    def damaged_backup_path(self):
        return self._damaged_backup_path

    def _quarantine_damaged_minds_file_unlocked(self, reason):
        stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime())
        base = "%s.corrupt.%s" % (self._minds_path, stamp)
        dest = base
        idx = 1
        while os.path.exists(dest):
            dest = "%s.%d" % (base, idx)
            idx += 1
        try:
            os.replace(self._minds_path, dest)
            try:
                os.chmod(dest, 0o600)
            except OSError:
                pass
            self._damaged_backup_path = dest
            self._minds_corrupt_in_place = False
            self._log("damaged minds.json (%s); moved aside to %s"
                      % (reason, os.path.basename(dest)))
        except OSError as exc:
            self._minds_corrupt_in_place = True
            self._log("damaged minds.json (%s); failed to move aside: %s"
                      % (reason, exc.__class__.__name__))

    def _load_user_minds_unlocked(self):
        if not os.path.isfile(self._minds_path):
            return [], True
        try:
            with open(self._minds_path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
        except (OSError, ValueError) as exc:
            self._quarantine_damaged_minds_file_unlocked(exc.__class__.__name__)
            return [], False
        raw_list = data.get("minds") if isinstance(data, dict) else None
        if not isinstance(raw_list, list):
            self._quarantine_damaged_minds_file_unlocked("invalid schema")
            return [], False
        loaded = []
        seen = set(self._builtin_ids)
        for entry in raw_list:
            if not isinstance(entry, dict):
                continue
            mid = entry.get("id", "")
            if not isinstance(mid, str) or not USER_MIND_ID_RE.match(mid) or mid in seen:
                continue
            cleaned, err_code, _ = validate_mind_fields(
                entry.get("name", ""),
                entry.get("status", ""),
                entry.get("instructions", ""),
                entry.get("marble", "blue2"),
                entry.get("web_search", False),
                entry.get("voice", ""),
                entry.get("actions", False),
            )
            if err_code is not None:
                continue
            seen.add(mid)
            cleaned["id"] = mid
            cleaned["agent"] = mid
            cleaned["builtin"] = False
            cleaned["workspace_dir"] = self._user_workspace
            loaded.append(cleaned)
        return loaded, True

    def _save_user_minds_unlocked(self):
        serializable = []
        for m in self._user_minds:
            serializable.append({
                "id": m["id"],
                "name": m["name"],
                "status": m["status"],
                "instructions": m["instructions"],
                "marble": m["marble"],
                "web_search": bool(m["web_search"]),
                "actions": bool(m.get("actions", False)),
                "voice": m["voice"],
            })
        payload = json.dumps({"minds": serializable}, ensure_ascii=False, indent=2, sort_keys=True)
        _atomic_write_bytes(self._minds_path, payload.encode("utf-8"), mode=0o600)

    def _write_agent_file_unlocked(self, mind):
        os.makedirs(self._agents_dir, mode=0o700, exist_ok=True)
        md = render_mind_agent_md(mind)
        ok, reason = verify_agent_frontmatter(md)
        if not ok:
            raise ValueError("generated invalid agent frontmatter: %s" % reason)
        path = os.path.join(self._agents_dir, "%s.md" % mind["id"])
        _atomic_write_bytes(path, md.encode("utf-8"), mode=0o600)
        return path

    def _sync_agent_files_unlocked(self, prune_orphans=True):
        os.makedirs(self._agents_dir, mode=0o700, exist_ok=True)
        expected = set()
        for m in self._user_minds:
            self._write_agent_file_unlocked(m)
            expected.add("%s.md" % m["id"])
        if not prune_orphans:
            return
        # Remove orphaned agent files that no longer belong to any user mind
        try:
            for fname in os.listdir(self._agents_dir):
                if fname not in expected:
                    full = os.path.join(self._agents_dir, fname)
                    if os.path.isfile(full) or os.path.islink(full):
                        try:
                            os.remove(full)
                        except OSError:
                            pass
        except OSError:
            pass

    def list_minds(self):
        with self._lock:
            return [dict(m) for m in self._builtins] + [dict(m) for m in self._user_minds]

    def get_mind(self, mind_id):
        if not isinstance(mind_id, str) or not mind_id:
            return None
        with self._lock:
            for m in self._builtins:
                if m["id"] == mind_id:
                    return dict(m)
            for m in self._user_minds:
                if m["id"] == mind_id:
                    return dict(m)
        return None

    def is_builtin(self, mind_id):
        return isinstance(mind_id, str) and mind_id in self._builtin_ids

    def create_mind(self, name, status, instructions, marble, web_search,
                    voice="", actions=False):
        cleaned, err_code, err_msg = validate_mind_fields(
            name, status, instructions, marble, web_search, voice, actions)
        if err_code is not None:
            return None, (err_code, err_msg, 400)

        with self._lock:
            if self._minds_corrupt_in_place:
                return None, (
                    "minds_store_damaged",
                    "minds.json is damaged and could not be backed up; refusing to overwrite it.",
                    500,
                )
            if len(self._builtins) + len(self._user_minds) >= self._max_minds:
                return None, (
                    "mind_limit",
                    "Maximum number of Minds reached (%d)." % self._max_minds,
                    400,
                )
            existing_ids = set(self._builtin_ids) | {m["id"] for m in self._user_minds}
            mind_id = ""
            for _ in range(32):
                cand = "m_%s" % secrets.token_hex(4)
                if cand not in existing_ids:
                    mind_id = cand
                    break
            if not mind_id:
                return None, ("internal_error", "Could not allocate Mind ID.", 500)

            mind = dict(cleaned)
            mind["id"] = mind_id
            mind["agent"] = mind_id
            mind["builtin"] = False
            mind["workspace_dir"] = self._user_workspace

            self._write_agent_file_unlocked(mind)
            self._user_minds.append(mind)
            self._save_user_minds_unlocked()
            return dict(mind), None

    def update_mind(self, mind_id, name, status, instructions, marble, web_search,
                    voice="", actions=False):
        if not isinstance(mind_id, str) or not mind_id:
            return None, ("unknown_mind", "Unknown Mind.", 400)
        if mind_id in self._builtin_ids:
            return None, ("builtin_readonly", "Built-in Minds cannot be edited.", 403)
        if not USER_MIND_ID_RE.match(mind_id):
            return None, ("unknown_mind", "Unknown Mind.", 400)

        cleaned, err_code, err_msg = validate_mind_fields(
            name, status, instructions, marble, web_search, voice, actions)
        if err_code is not None:
            return None, (err_code, err_msg, 400)

        with self._lock:
            if self._minds_corrupt_in_place:
                return None, (
                    "minds_store_damaged",
                    "minds.json is damaged and could not be backed up; refusing to overwrite it.",
                    500,
                )
            target_idx = None
            for idx, m in enumerate(self._user_minds):
                if m["id"] == mind_id:
                    target_idx = idx
                    break
            if target_idx is None:
                return None, ("unknown_mind", "Unknown Mind.", 404)

            updated = dict(cleaned)
            updated["id"] = mind_id
            updated["agent"] = mind_id
            updated["builtin"] = False
            updated["workspace_dir"] = self._user_workspace

            self._write_agent_file_unlocked(updated)
            self._user_minds[target_idx] = updated
            self._save_user_minds_unlocked()
            return dict(updated), None

    def delete_mind(self, mind_id):
        if not isinstance(mind_id, str) or not mind_id:
            return False, ("unknown_mind", "Unknown Mind.", 400)
        if mind_id in self._builtin_ids:
            return False, ("builtin_readonly", "Built-in Minds cannot be deleted.", 403)
        if not USER_MIND_ID_RE.match(mind_id):
            return False, ("unknown_mind", "Unknown Mind.", 400)

        with self._lock:
            if self._minds_corrupt_in_place:
                return False, (
                    "minds_store_damaged",
                    "minds.json is damaged and could not be backed up; refusing to overwrite it.",
                    500,
                )
            target_idx = None
            for idx, m in enumerate(self._user_minds):
                if m["id"] == mind_id:
                    target_idx = idx
                    break
            if target_idx is None:
                return False, ("unknown_mind", "Unknown Mind.", 404)

            self._user_minds.pop(target_idx)
            self._save_user_minds_unlocked()
            agent_path = os.path.join(self._agents_dir, "%s.md" % mind_id)
            if os.path.exists(agent_path):
                try:
                    os.remove(agent_path)
                except OSError:
                    pass
            return True, None

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Configuration and buddy definitions for g4-chat (stdlib only)."""

import configparser
import json
import os
import re

import layout

_MODEL_RE = re.compile(r"\A[A-Za-z0-9._-]{1,80}\Z")
_BUDDY_ID_RE = re.compile(r"\A[a-z0-9_-]{1,32}\Z")

KNOWN_BACKENDS = ("agy", "echo")

DEFAULT_CONFIG_FILE = os.environ.get("G4CHAT_CONFIG", "/etc/g4chat.conf")
DEFAULT_VAR_DIR = os.environ.get("G4CHAT_VAR", "/var/lib/g4chat")
DEFAULT_CHAT_ETC = os.environ.get(
    "G4CHAT_ETC", os.path.join(layout.ETC_DIR, "chat"))

DEFAULTS = {
    "backend": "agy",
    "model": "gemini-4-neon-low",
    "bind_host": "127.0.0.1",
    "bind_port": 8082,
    "max_messages_per_minute": 6,
    "max_messages_per_day": 150,
    "answer_timeout_seconds": 120,
    "max_answer_chars": 8000,
    "max_message_chars": 4000,
    "max_active_processes": 2,
    "process_idle_seconds": 600,
    "conversation_idle_hours": 6,
    "wait_timeout_seconds": 10,
    "max_minds": 12,
    "agy_bin": "/home/g4chat/.local/bin/agy",
}


class ChatConfigError(ValueError):
    """Raised when g4-chat configuration or buddy definitions are invalid."""


class ChatConfig(object):
    """Validated runtime configuration for g4-chat."""

    def __init__(self, **kw):
        vals = dict(DEFAULTS)
        vals.update(kw)

        self.backend = _validate_backend(vals["backend"])
        self.model = _validate_model(vals["model"])
        self.bind_host = str(vals["bind_host"]).strip() or "127.0.0.1"
        self.bind_port = _validate_int("bind_port", vals["bind_port"], 1, 65535)
        self.max_messages_per_minute = _validate_int(
            "max_messages_per_minute", vals["max_messages_per_minute"], 1, 1000)
        self.max_messages_per_day = _validate_int(
            "max_messages_per_day", vals["max_messages_per_day"], 1, 100000)
        self.answer_timeout_seconds = _validate_float(
            "answer_timeout_seconds", vals["answer_timeout_seconds"], 1.0, 600.0)
        self.max_answer_chars = _validate_int(
            "max_answer_chars", vals["max_answer_chars"], 100, 100000)
        self.max_message_chars = _validate_int(
            "max_message_chars", vals["max_message_chars"], 10, 16000)
        self.max_active_processes = _validate_int(
            "max_active_processes", vals["max_active_processes"], 1, 8)
        self.process_idle_seconds = _validate_float(
            "process_idle_seconds", vals["process_idle_seconds"], 1.0, 86400.0)
        self.conversation_idle_hours = _validate_float(
            "conversation_idle_hours", vals["conversation_idle_hours"], 0.01, 720.0)
        self.wait_timeout_seconds = _validate_float(
            "wait_timeout_seconds", vals["wait_timeout_seconds"], 0.1, 30.0)
        self.max_minds = _validate_int(
            "max_minds", vals["max_minds"], 3, 50)
        self.agy_bin = str(vals["agy_bin"]).strip()
        if not self.agy_bin:
            raise ChatConfigError("agy_bin must not be empty")

        chat_etc = vals.get("chat_etc") or os.environ.get(
            "G4CHAT_ETC", os.path.join(layout.ETC_DIR, "chat"))
        self.chat_etc = chat_etc
        self.buddies_path = vals.get("buddies_path") or os.environ.get(
            "G4CHAT_BUDDIES", os.path.join(chat_etc, "buddies.json"))
        self.settings_path = vals.get("settings_path") or os.environ.get(
            "G4CHAT_SETTINGS", os.path.join(chat_etc, "settings.json"))
        self.workspace_dir = vals.get("workspace_dir") or os.environ.get(
            "G4CHAT_WORKSPACE", os.path.join(chat_etc, "workspace"))
        self.var_dir = vals.get("var_dir") or os.environ.get(
            "G4CHAT_VAR", DEFAULT_VAR_DIR)


def _validate_backend(value):
    text = ("" if value is None else str(value)).strip().lower()
    if text not in KNOWN_BACKENDS:
        raise ChatConfigError(
            "unknown backend %r (expected one of: %s)"
            % (text, ", ".join(KNOWN_BACKENDS))
        )
    return text


def _validate_model(value):
    text = ("" if value is None else str(value)).strip()
    if not _MODEL_RE.match(text):
        raise ChatConfigError("invalid model name")
    return text


def _validate_int(name, value, lo, hi):
    try:
        iv = int(value)
    except (TypeError, ValueError):
        raise ChatConfigError("%s must be an integer" % name)
    if iv < lo or iv > hi:
        raise ChatConfigError("%s must be between %d and %d" % (name, lo, hi))
    return iv


def _validate_float(name, value, lo, hi):
    try:
        fv = float(value)
    except (TypeError, ValueError):
        raise ChatConfigError("%s must be a number" % name)
    if fv < lo or fv > hi:
        raise ChatConfigError("%s must be between %s and %s" % (name, lo, hi))
    return fv


def load_chat_config(path=None, **overrides):
    """Load /etc/g4chat.conf (or `path`), falling back to safe defaults."""
    cfg_path = os.environ.get("G4CHAT_CONFIG", DEFAULT_CONFIG_FILE) if path is None else path
    kw = {}
    if cfg_path and os.path.exists(cfg_path):
        parser = configparser.ConfigParser(interpolation=None)
        try:
            with open(cfg_path, "r", encoding="utf-8") as fh:
                parser.read_file(fh)
        except (OSError, configparser.Error) as exc:
            raise ChatConfigError("cannot read config %s: %s"
                                  % (cfg_path, exc.__class__.__name__))
        if parser.has_section("chat"):
            sec = parser["chat"]
            for key in DEFAULTS:
                if key in sec:
                    kw[key] = sec[key]
    kw.update(overrides)
    return ChatConfig(**kw)


def validate_buddy_id(buddy_id):
    """Return canonical buddy_id or raise ChatConfigError."""
    if not isinstance(buddy_id, str) or not _BUDDY_ID_RE.match(buddy_id):
        raise ChatConfigError("invalid buddy id")
    return buddy_id


def load_buddies(path):
    """Load and validate buddy definitions from buddies.json.

    Returns an ordered list of buddy dicts.
    """
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError) as exc:
        raise ChatConfigError("cannot load buddies from %s: %s"
                              % (path, exc.__class__.__name__))
    raw_list = data.get("buddies") if isinstance(data, dict) else None
    if not isinstance(raw_list, list) or not raw_list:
        raise ChatConfigError("buddies.json must contain a non-empty 'buddies' list")

    buddies = []
    seen = set()
    for entry in raw_list:
        if not isinstance(entry, dict):
            raise ChatConfigError("each buddy entry must be an object")
        bid = validate_buddy_id(entry.get("id", ""))
        if bid in seen:
            raise ChatConfigError("duplicate buddy id: %s" % bid)
        seen.add(bid)
        name = str(entry.get("name", "")).strip()
        if not name:
            raise ChatConfigError("buddy %s missing name" % bid)
        agent = validate_buddy_id(entry.get("agent", bid))
        buddies.append({
            "id": bid,
            "name": name,
            "status": str(entry.get("status", "")).strip(),
            "agent": agent,
            "marble": str(entry.get("marble", "")).strip(),
            "web_search": bool(entry.get("web_search", False)),
            "actions": bool(entry.get("actions", False)),
            "voice": str(entry.get("voice", "")).strip(),
        })
    return buddies

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Read /etc/g4music.conf and provide defaults.

Standard library only.  No secrets live in this file.
"""

import configparser
import os
import re

import layout

_BRAND_RE = re.compile(r"\A[A-Za-z0-9_-]{0,80}\Z")

DEFAULTS = {
    "brand_account": "",
    "signed_out": False,
    "playlist_save": True,
    "cache_limit_mb": 1000,
    "min_free_mb": 700,
    "prefetch": 2,
    "max_fetches_per_hour": 40,
    "max_fetches_per_day": 200,
    "debounce_seconds": 1.5,
    "fetch_timeout_seconds": 600,
    "pause_seconds": 3600,
    "metadata_ttl_seconds": 600,
    "bind_host": "127.0.0.1",
    "bind_port": 8081,
    # Video streaming defaults live in code because /etc/g4music.conf is not
    # overwritten on upgrade.
    "video_max_prepares_per_hour": 20,
    "video_max_prepares_per_day": 100,
    "video_max_duration_seconds": 10800,
    "video_search_timeout_seconds": 30,
    "video_search_ttl_seconds": 600,
    "fetch_lock_wait_seconds": 300,
}


class ConfigError(ValueError):
    """Raised when /etc/g4music.conf cannot be parsed or has invalid values."""


class ServerConfig(object):
    """Parsed configuration for g4-server and helpers."""

    def __init__(self, **kw):
        values = dict(DEFAULTS)
        values.update(kw)
        self.brand_account = _validate_brand(values["brand_account"])
        self.signed_out = _validate_bool("signed_out", values["signed_out"])
        self.playlist_save = _validate_bool("playlist_save", values["playlist_save"])
        self.cache_limit_mb = _validate_int(
            "cache_limit_mb", values["cache_limit_mb"], 1, 1000000)
        self.min_free_mb = _validate_int(
            "min_free_mb", values["min_free_mb"], 0, 1000000)
        self.prefetch = _validate_int(
            "prefetch", values["prefetch"], 0, 10)
        self.max_fetches_per_hour = _validate_int(
            "max_fetches_per_hour", values["max_fetches_per_hour"], 1, 10000)
        self.max_fetches_per_day = _validate_int(
            "max_fetches_per_day", values["max_fetches_per_day"], 1, 100000)
        self.debounce_seconds = _validate_float(
            "debounce_seconds", values["debounce_seconds"], 0.0, 60.0)
        self.fetch_timeout_seconds = _validate_int(
            "fetch_timeout_seconds", values["fetch_timeout_seconds"], 10, 3600)
        self.pause_seconds = _validate_int(
            "pause_seconds", values["pause_seconds"], 1, 86400)
        self.metadata_ttl_seconds = _validate_int(
            "metadata_ttl_seconds", values["metadata_ttl_seconds"], 0, 86400)
        self.bind_host = str(values["bind_host"]).strip() or "127.0.0.1"
        self.bind_port = _validate_int(
            "bind_port", values["bind_port"], 1, 65535)
        self.video_max_prepares_per_hour = _validate_int(
            "video_max_prepares_per_hour",
            values["video_max_prepares_per_hour"], 1, 10000)
        self.video_max_prepares_per_day = _validate_int(
            "video_max_prepares_per_day",
            values["video_max_prepares_per_day"], 1, 100000)
        self.video_max_duration_seconds = _validate_int(
            "video_max_duration_seconds",
            values["video_max_duration_seconds"], 60, 86400)
        self.video_search_timeout_seconds = _validate_int(
            "video_search_timeout_seconds",
            values["video_search_timeout_seconds"], 1, 300)
        self.video_search_ttl_seconds = _validate_int(
            "video_search_ttl_seconds",
            values["video_search_ttl_seconds"], 0, 86400)
        self.fetch_lock_wait_seconds = _validate_int(
            "fetch_lock_wait_seconds",
            values["fetch_lock_wait_seconds"], 0, 3600)

    @property
    def cache_limit_bytes(self):
        return self.cache_limit_mb * 1024 * 1024

    @property
    def min_free_bytes(self):
        return self.min_free_mb * 1024 * 1024


def _validate_brand(value):
    text = ("" if value is None else str(value)).strip()
    if not _BRAND_RE.match(text):
        raise ConfigError("invalid brand_account value")
    return text


def _validate_bool(name, value):
    if isinstance(value, bool):
        return value
    text = ("" if value is None else str(value)).strip().lower()
    if text in ("yes", "true", "1", "on"):
        return True
    if text in ("no", "false", "0", "off", ""):
        return False
    raise ConfigError("%s must be yes or no" % name)


def _validate_int(name, value, lo, hi):
    try:
        iv = int(value)
    except (TypeError, ValueError):
        raise ConfigError("%s must be an integer" % name)
    if iv < lo or iv > hi:
        raise ConfigError("%s must be between %d and %d" % (name, lo, hi))
    return iv


def _validate_float(name, value, lo, hi):
    try:
        fv = float(value)
    except (TypeError, ValueError):
        raise ConfigError("%s must be a number" % name)
    if fv < lo or fv > hi:
        raise ConfigError("%s must be between %s and %s" % (name, lo, hi))
    return fv


def load_config(path=None):
    """Load configuration from `path` (default /etc/g4music.conf).

    If the file does not exist, returns ServerConfig with defaults.
    """
    cfg_path = layout.CONFIG_FILE if path is None else path
    if not cfg_path or not os.path.exists(cfg_path):
        return ServerConfig()
    parser = configparser.ConfigParser(interpolation=None)
    try:
        with open(cfg_path, "r", encoding="utf-8") as f:
            parser.read_file(f)
    except (OSError, configparser.Error) as exc:
        raise ConfigError("cannot read config %s: %s"
                          % (cfg_path, exc.__class__.__name__))
    if not parser.has_section("server"):
        return ServerConfig()
    sec = parser["server"]
    kw = {}
    for key in DEFAULTS:
        if key in sec:
            kw[key] = sec[key]
    return ServerConfig(**kw)

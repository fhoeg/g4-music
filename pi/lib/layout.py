# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Filesystem layout and cable-side server address for g4-music.

Standard library only, so it runs on macOS (Python 3.9+) and on the Pi
(Debian 13 Python 3.13).

Environment overrides exist so the unit tests can exercise code without
touching /opt or /var:

    G4MUSIC_BASE    program directory (default /opt/g4music)
    G4MUSIC_VAR     data directory   (default /var/lib/g4music)
    G4MUSIC_CONFIG  config file      (default /etc/g4music.conf)
"""

import os

BASE_DIR = os.environ.get("G4MUSIC_BASE", "/opt/g4music")
VAR_DIR = os.environ.get("G4MUSIC_VAR", "/var/lib/g4music")
CONFIG_FILE = os.environ.get("G4MUSIC_CONFIG", "/etc/g4music.conf")

BIN_DIR = os.path.join(BASE_DIR, "bin")
LIB_DIR = os.path.join(BASE_DIR, "lib")
ETC_DIR = os.path.join(BASE_DIR, "etc")
VENV_DIR = os.path.join(BASE_DIR, "venv")
VENVS_DIR = os.path.join(BASE_DIR, "venvs")
VENV_PYTHON = os.path.join(VENV_DIR, "bin", "python3")
YTDLP_BIN = os.path.join(VENV_DIR, "bin", "yt-dlp")
FETCH_BIN = os.path.join(BIN_DIR, "g4-fetch")
PROBE_BIN = os.path.join(BIN_DIR, "g4-probe")
VERIFY_BIN = os.path.join(BIN_DIR, "g4-verify")

SECRETS_DIR = os.path.join(VAR_DIR, "secrets")
CACHE_DIR = os.path.join(VAR_DIR, "cache")
WORK_DIR = os.path.join(VAR_DIR, "work")
MEDIA_DIR = os.path.join(VAR_DIR, "media")
DROP_DIR = os.path.join(VAR_DIR, "drop")

COOKIE_FILE = os.path.join(SECRETS_DIR, "cookies.txt")
COOKIE_NAME = "cookies.txt"

SERVICE_USER = "g4music"

# Fixed cable-side address shared by both Tiger apps and the firewall.
SERVER_ADDR = "10.77.0.1"
SERVER_PORT = 8080
MEDIA_URL_BASE = "http://%s:%d/media" % (SERVER_ADDR, SERVER_PORT)

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Re-exec a script under the project virtualenv when a module is missing.

Standard library only.  Used by g4-probe, which needs ytmusicapi from
/opt/g4music/venv but may be started through /usr/bin/python3.

Why the path comparison uses the *given* paths and not os.path.realpath:
the venv's python3 is a symlink to the system python3, so both resolve
to the same real path and a realpath comparison would never switch.
"""

import os
import sys


class ExecEnvError(RuntimeError):
    """The venv is missing; the caller should report and fail."""


def ensure(venv_python, module_available, script_path,
           current_executable=None, argv=None):
    """Re-exec under `venv_python` if `module_available()` is False.

    Returns normally when the module is present, or when we already run
    the venv python (then the caller's own ImportError is the honest
    error).  Raises ExecEnvError when the venv does not exist.
    """
    current = current_executable or sys.executable
    if module_available():
        return
    if not os.path.exists(venv_python):
        raise ExecEnvError("no virtualenv at %s; run ./setup.sh first"
                           % venv_python)
    if os.path.abspath(current) == os.path.abspath(venv_python):
        return
    if argv is None:
        argv = sys.argv[1:]
    os.execv(venv_python, [venv_python, os.path.abspath(script_path)] + argv)

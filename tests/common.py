# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Shared test plumbing: make pi/lib importable and load scripts cleanly."""

import importlib.machinery
import importlib.util
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIB = os.path.join(ROOT, "pi", "lib")
if LIB not in sys.path:
    sys.path.insert(0, LIB)


def load_script(mod_name, path):
    """Load an extensionless script as a Python module (Python 3.9–3.13 safe).

    Python 3.13's spec_from_loader() does not populate __file__ unless
    has_location is True; using spec_from_file_location() and setting
    __file__ explicitly works across all Python 3 versions.
    """
    abs_path = os.path.abspath(path)
    loader = importlib.machinery.SourceFileLoader(mod_name, abs_path)
    spec = importlib.util.spec_from_file_location(
        mod_name, abs_path, loader=loader)
    mod = importlib.util.module_from_spec(spec)
    mod.__file__ = abs_path
    loader.exec_module(mod)
    return mod

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Unit tests for the virtualenv switch (verifier finding 4).

The bug was comparing os.path.realpath of the running python with the
venv python: both are symlinks to the same interpreter binary, so the
switch never happened.  The fixed logic compares the paths as given.
"""

import importlib.util
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

TESTS = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS)
import common  # noqa: F401

spec = importlib.util.spec_from_file_location(
    "execenv", os.path.join(os.path.dirname(TESTS), "pi", "lib",
                            "execenv.py"))
execenv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(execenv)


class EnsureTests(unittest.TestCase):
    def setUp(self):
        # A fake venv: venv/bin/python3, itself a symlink to another file,
        # just like the real venv (whose python3 links to the system one).
        self.dir = tempfile.mkdtemp()
        self.real_bin = os.path.join(self.dir, "system-python")
        open(self.real_bin, "w").close()
        self.venv_py = os.path.join(self.dir, "venv", "bin", "python3")
        os.makedirs(os.path.dirname(self.venv_py))
        os.symlink(self.real_bin, self.venv_py)

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_module_present_means_no_switch(self):
        calls = []
        with mock.patch.object(execenv.os, "execv",
                               side_effect=lambda *a: calls.append(a)):
            execenv.ensure(self.venv_py, lambda: True, "/x/g4-probe",
                           current_executable="/usr/bin/python3")
        self.assertEqual(calls, [])  # never re-exec'd

    def test_missing_module_and_missing_venv_raises(self):
        with self.assertRaises(execenv.ExecEnvError):
            execenv.ensure(os.path.join(self.dir, "nope", "python3"),
                           lambda: False, "/x/g4-probe",
                           current_executable="/usr/bin/python3")

    def test_missing_module_switches_to_the_venv_python(self):
        calls = []
        with mock.patch.object(execenv.os, "execv",
                               side_effect=lambda py, argv:
                               calls.append((py, argv))):
            execenv.ensure(self.venv_py, lambda: False,
                           "/opt/g4music/bin/g4-probe",
                           current_executable="/usr/bin/python3",
                           argv=["--extra", "arg"])
        self.assertEqual(len(calls), 1)
        py, argv = calls[0]
        self.assertEqual(py, self.venv_py)
        self.assertEqual(argv[0], self.venv_py)
        self.assertEqual(argv[1], "/opt/g4music/bin/g4-probe")
        self.assertIn("--extra", argv)

    def test_already_running_the_venv_python_does_not_loop(self):
        # The venv python's realpath is the system interpreter; the
        # comparison must use the given paths, or this case would
        # re-exec forever (that was finding 4).
        calls = []
        with mock.patch.object(execenv.os, "execv",
                               side_effect=lambda *a: calls.append(a)):
            execenv.ensure(self.venv_py, lambda: False, "/x/g4-probe",
                           current_executable=self.venv_py)
        self.assertEqual(calls, [])

    def test_realpath_comparison_would_have_broken(self):
        # Documents the original bug: the two paths share a realpath even
        # though only one of them is the venv python.
        self.assertEqual(os.path.realpath(self.venv_py),
                         os.path.realpath(self.real_bin))
        self.assertNotEqual(os.path.abspath(self.venv_py),
                            os.path.abspath(self.real_bin))


if __name__ == "__main__":
    unittest.main()

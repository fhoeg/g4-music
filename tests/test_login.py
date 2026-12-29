# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Offline unit tests for tools/login using imitation firefox and ssh."""

import importlib.machinery
import importlib.util
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS_DIR)
LOGIN_PATH = os.path.join(ROOT, "tools", "login")
PI_LIB = os.path.join(ROOT, "pi", "lib")
SETUP_SH = os.path.join(ROOT, "setup.sh")

if PI_LIB not in sys.path:
    sys.path.insert(0, PI_LIB)
import cookies  # noqa: E402


def _load_login_module():
    loader = importlib.machinery.SourceFileLoader("g4_tools_login", LOGIN_PATH)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def _write_exe(path, content):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)
    os.chmod(path, 0o755)


class LoginToolTests(unittest.TestCase):
    def setUp(self):
        self.mod = _load_login_module()
        self.tmp = tempfile.mkdtemp(prefix="g4-login-test-")
        self.mock_bin = os.path.join(self.tmp, "bin")
        self.pi_home = os.path.join(self.tmp, "pi-home")
        self.record_dir = os.path.join(self.tmp, "rec")
        os.makedirs(self.mock_bin)
        os.makedirs(self.pi_home)
        os.makedirs(self.record_dir)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _make_fake_firefox(self, mode="signed_in_wal"):
        """Create an imitation firefox binary in self.mock_bin."""
        ff_path = os.path.join(self.mock_bin, "firefox")
        rec_dir = self.record_dir
        script = f"""#!{sys.executable}
import json, os, shutil, sqlite3, stat, sys, tempfile, time

args = sys.argv[1:]
rec_dir = {rec_dir!r}
mode = {mode!r}

profile = None
for i, a in enumerate(args):
    if a == "--profile" and i + 1 < len(args):
        profile = args[i + 1]

info = {{
    "args": args,
    "profile": profile,
    "profile_mode": oct(stat.S_IMODE(os.stat(profile).st_mode)) if profile else None,
    "profile_empty_on_start": (os.listdir(profile) == []) if profile else False,
}}
with open(os.path.join(rec_dir, "firefox.json"), "w", encoding="utf-8") as fh:
    json.dump(info, fh)

if mode == "sleep_until_signal":
    with open(os.path.join(rec_dir, "firefox.ready"), "w", encoding="utf-8") as fh:
        fh.write(str(os.getpid()))
    time.sleep(30)
    sys.exit(0)

if mode == "no_db":
    sys.exit(0)

rows = [
    (".google.com", "/", 1, 1893456000, "SID", "GOOGLE_SECRET_NEVER_SEND", 0),
    ("accounts.google.com", "/", 1, 1893456000, "LSID", "ACCOUNTS_SECRET_NEVER_SEND", 1),
    (".notyoutube.com", "/", 1, 1893456000, "__Secure-3PAPISID", "LOOKALIKE_SECRET", 0),
    ("youtube.com.evil.example", "/", 1, 1893456000, "__Secure-3PAPISID", "EVIL_SECRET", 0),
    (".youtube.com", "/", 1, 1893456000, "VISITOR_INFO1_LIVE", "anon-token-demo", 1),
]
if mode == "signed_in_wal":
    rows.extend([
        (".youtube.com", "/", 1, 1893456000, "__Secure-3PAPISID", "FAKE_APISID_VALUE_123456", 0),
        (".youtube.com", "/", 1, 1893456000, "LOGIN_INFO", "FAKE_LOGIN_INFO_VALUE_789", 1),
        ("music.youtube.com", "/", 1, 1893456000, "PREF", "f6=8", 0),
    ])

staging = tempfile.mkdtemp(prefix="ff-wal-")
try:
    stage_db = os.path.join(staging, "cookies.sqlite")
    w = sqlite3.connect(stage_db)
    w.execute("PRAGMA journal_mode=WAL")
    w.execute("PRAGMA wal_autocheckpoint=0")
    w.execute(
        "CREATE TABLE moz_cookies ("
        "id INTEGER PRIMARY KEY, host TEXT, path TEXT, isSecure INTEGER, "
        "expiry INTEGER, name TEXT, value TEXT, isHttpOnly INTEGER)"
    )
    w.commit()
    r = sqlite3.connect(stage_db)
    r.execute("BEGIN")
    r.execute("SELECT COUNT(*) FROM moz_cookies").fetchall()
    w.executemany(
        "INSERT INTO moz_cookies "
        "(host, path, isSecure, expiry, name, value, isHttpOnly) "
        "VALUES (?, ?, ?, ?, ?, ?, ?)",
        rows,
    )
    w.commit()
    for suf in ("", "-wal", "-shm"):
        src = stage_db + suf
        if os.path.isfile(src):
            shutil.copy2(src, os.path.join(profile, "cookies.sqlite" + suf))
    r.close()
    w.close()
finally:
    shutil.rmtree(staging, ignore_errors=True)
"""
        _write_exe(ff_path, script)
        return ff_path

    def _make_fake_ssh(self, has_installer=True, fail_upload=False):
        """Create an imitation ssh binary that runs upload script against pi_home."""
        ssh_path = os.path.join(self.mock_bin, "ssh")
        rec_dir = self.record_dir
        pi_home = self.pi_home
        script = f"""#!{sys.executable}
import json, os, subprocess, sys

rec_dir = {rec_dir!r}
pi_home = {pi_home!r}
has_installer = {has_installer!r}
fail_upload = {fail_upload!r}

args = sys.argv[1:]
calls_path = os.path.join(rec_dir, "ssh_calls.jsonl")
with open(calls_path, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(args) + "\\n")

# Interactive installer call: ssh -t -- target 'sudo /opt/g4music/bin/g4-install-cookies ...'
if "-t" in args:
    sys.stdout.write("g4-install-cookies: simulated install OK\\n")
    cookie_path = os.path.join(pi_home, "cookies.txt")
    if os.path.isfile(cookie_path):
        os.unlink(cookie_path)
    sys.exit(0)

if fail_upload:
    sys.stderr.write("ssh: connect to host pi port 22: Connection refused\\n")
    sys.exit(255)

# Execute the remote upload script in a local /bin/sh with HOME=pi_home,
# substituting the installer check so we control HAS_INSTALLER offline.
remote_script = args[-1]
if has_installer:
    remote_script = remote_script.replace(
        "[ -x /opt/g4music/bin/g4-install-cookies ]", "true"
    )
else:
    remote_script = remote_script.replace(
        "[ -x /opt/g4music/bin/g4-install-cookies ]", "false"
    )

payload = sys.stdin.buffer.read()
env = os.environ.copy()
env["HOME"] = pi_home
proc = subprocess.run(["/bin/sh", "-c", remote_script], input=payload, env=env)
sys.exit(proc.returncode)
"""
        _write_exe(ssh_path, script)
        return ssh_path

    def _run_tool(self, args, stdin_text=None, extra_env=None):
        env = os.environ.copy()
        env["PATH"] = self.mock_bin + os.pathsep + "/usr/bin:/bin"
        env["TMPDIR"] = self.tmp
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            [sys.executable, LOGIN_PATH] + args,
            input=stdin_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )

    def _read_ssh_calls(self):
        path = os.path.join(self.record_dir, "ssh_calls.jsonl")
        if not os.path.isfile(path):
            return []
        import json
        with open(path, "r", encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]

    # --- Tests ---------------------------------------------------------------

    def test_wal_extraction_filters_youtube_only_and_offers_install(self):
        import json
        self._make_fake_firefox("signed_in_wal")
        self._make_fake_ssh(has_installer=True)

        # Decline install first so ~/cookies.txt stays in pi_home for inspection.
        res = self._run_tool(["pi@198.51.100.42"], stdin_text="n\n")
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)

        # 1) Firefox called with --no-remote --profile <0700 empty dir> https://www.youtube.com
        with open(os.path.join(self.record_dir, "firefox.json"), "r", encoding="utf-8") as fh:
            ff = json.load(fh)
        self.assertEqual(ff["args"][:2], ["--no-remote", "--profile"])
        self.assertEqual(ff["args"][3], "https://www.youtube.com")
        self.assertEqual(ff["profile_mode"], "0o700")
        self.assertTrue(ff["profile_empty_on_start"])
        # Temporary profile deleted on exit
        self.assertFalse(os.path.exists(ff["profile"]))

        # 2) Remote ~/cookies.txt exists with mode 0600 (umask 077), contains only youtube.com
        remote_cookies = os.path.join(self.pi_home, "cookies.txt")
        self.assertTrue(os.path.isfile(remote_cookies))
        self.assertEqual(stat.S_IMODE(os.stat(remote_cookies).st_mode), 0o600)
        with open(remote_cookies, "r", encoding="utf-8") as fh:
            text = fh.read()
        parsed = cookies.parse(text, require_header=True)
        self.assertTrue(cookies.has_apisid(parsed))
        self.assertTrue(cookies.has_login(parsed))
        domains = {c.domain for c in parsed}
        self.assertEqual(domains, {".youtube.com", "music.youtube.com"})
        self.assertNotIn("GOOGLE_SECRET_NEVER_SEND", text)
        self.assertNotIn("LOOKALIKE_SECRET", text)
        self.assertNotIn("EVIL_SECRET", text)

        # 3) No secrets leaked in stdout, stderr, or ssh argv; no local cookies.txt in TMPDIR
        ssh_calls = self._read_ssh_calls()
        self.assertEqual(len(ssh_calls), 1)
        combined = res.stdout + res.stderr + json.dumps(ssh_calls) + json.dumps(ff)
        for secret in ("FAKE_APISID_VALUE_123456", "FAKE_LOGIN_INFO_VALUE_789", "GOOGLE_SECRET_NEVER_SEND"):
            self.assertNotIn(secret, combined)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "cookies.txt")))

        # 4) EOF on install prompt skips sudo safely
        os.unlink(os.path.join(self.record_dir, "ssh_calls.jsonl"))
        res_eof = self._run_tool(["pi@198.51.100.42"], stdin_text="")
        self.assertEqual(res_eof.returncode, 0, msg=res_eof.stderr + res_eof.stdout)
        self.assertEqual(len(self._read_ssh_calls()), 1)

        # 5) Accepting the install prompt runs ssh -t ... sudo g4-install-cookies
        os.unlink(os.path.join(self.record_dir, "ssh_calls.jsonl"))
        res_yes = self._run_tool(["pi@198.51.100.42"], stdin_text="y\n")
        self.assertEqual(res_yes.returncode, 0, msg=res_yes.stderr + res_yes.stdout)
        ssh_calls_yes = self._read_ssh_calls()
        self.assertEqual(len(ssh_calls_yes), 2)
        self.assertEqual(ssh_calls_yes[1][0], "-t")
        self.assertIn("sudo /opt/g4music/bin/g4-install-cookies", ssh_calls_yes[1][-1])
        self.assertFalse(os.path.exists(remote_cookies))

    def test_does_not_race_waiting_setup_sh_login(self):
        self._make_fake_firefox("signed_in_wal")
        self._make_fake_ssh(has_installer=True)

        # Simulate setup.sh waiting for ~/cookies.txt with a live PID (our own PID).
        marker = os.path.join(self.pi_home, ".g4-setup-login-waiting")
        with open(marker, "w", encoding="utf-8") as fh:
            fh.write("%d\n" % os.getpid())

        res = self._run_tool(["pi@198.51.100.42"], stdin_text="y\n")
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("setup.sh login step is waiting", res.stdout)
        # Must NOT run a second ssh -t sudo call or remove ~/cookies.txt!
        self.assertEqual(len(self._read_ssh_calls()), 1)
        self.assertTrue(os.path.isfile(os.path.join(self.pi_home, "cookies.txt")))

        # A stale marker with a non-existent PID does NOT block the install offer.
        with open(marker, "w", encoding="utf-8") as fh:
            fh.write("99999999\n")
        os.unlink(os.path.join(self.record_dir, "ssh_calls.jsonl"))
        res_stale = self._run_tool(["pi@198.51.100.42"], stdin_text="y\n")
        self.assertEqual(res_stale.returncode, 0, msg=res_stale.stderr + res_stale.stdout)
        self.assertEqual(len(self._read_ssh_calls()), 2)

    def test_no_installer_on_pi_uploads_without_offering_sudo(self):
        self._make_fake_firefox("signed_in_wal")
        self._make_fake_ssh(has_installer=False)

        res = self._run_tool(["pi@198.51.100.42"], stdin_text="y\n")
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("is not installed on the Pi yet", res.stdout)
        self.assertEqual(len(self._read_ssh_calls()), 1)
        self.assertTrue(os.path.isfile(os.path.join(self.pi_home, "cookies.txt")))

    def test_not_signed_in_and_missing_db_fail_cleanly_and_clean_profile(self):
        import json
        self._make_fake_ssh(has_installer=True)

        # 1) Signed out (missing __Secure-3PAPISID)
        self._make_fake_firefox("signed_out")
        res = self._run_tool(["pi@198.51.100.42"])
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("__Secure-3PAPISID", res.stderr)
        self.assertIn("not appear to be signed in", res.stderr)
        self.assertEqual(self._read_ssh_calls(), [])
        with open(os.path.join(self.record_dir, "firefox.json"), "r", encoding="utf-8") as fh:
            ff = json.load(fh)
        self.assertFalse(os.path.exists(ff["profile"]))

        # 2) Missing cookies.sqlite
        self._make_fake_firefox("no_db")
        res_nodb = self._run_tool(["pi@198.51.100.42"])
        self.assertNotEqual(res_nodb.returncode, 0)
        self.assertIn("no cookies.sqlite", res_nodb.stderr)
        self.assertEqual(self._read_ssh_calls(), [])
        with open(os.path.join(self.record_dir, "firefox.json"), "r", encoding="utf-8") as fh:
            ff2 = json.load(fh)
        self.assertFalse(os.path.exists(ff2["profile"]))

    def test_ctrl_c_and_ssh_failure_always_delete_temp_profile(self):
        import json
        # 1) Ctrl-C (SIGINT) while Firefox is still running
        self._make_fake_firefox("sleep_until_signal")
        self._make_fake_ssh(has_installer=True)
        env = os.environ.copy()
        env["PATH"] = self.mock_bin + os.pathsep + "/usr/bin:/bin"
        env["TMPDIR"] = self.tmp
        proc = subprocess.Popen(
            [sys.executable, LOGIN_PATH, "pi@198.51.100.42"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        ready_file = os.path.join(self.record_dir, "firefox.ready")
        deadline = time.time() + 5.0
        while not os.path.isfile(ready_file) and time.time() < deadline:
            time.sleep(0.05)
        self.assertTrue(os.path.isfile(ready_file), "imitation firefox did not start")

        proc.send_signal(signal.SIGINT)
        _out, err = proc.communicate(timeout=5)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("cancelled", err)
        with open(os.path.join(self.record_dir, "firefox.json"), "r", encoding="utf-8") as fh:
            ff = json.load(fh)
        self.assertFalse(os.path.exists(ff["profile"]))
        self.assertEqual(self._read_ssh_calls(), [])

        # 2) SSH failure cleans up temp profile and never prints secrets
        self._make_fake_firefox("signed_in_wal")
        self._make_fake_ssh(has_installer=True, fail_upload=True)
        res_err = self._run_tool(["pi@198.51.100.42"])
        self.assertNotEqual(res_err.returncode, 0)
        self.assertIn("ssh upload", res_err.stderr)
        self.assertNotIn("FAKE_APISID_VALUE_123456", res_err.stdout + res_err.stderr)
        with open(os.path.join(self.record_dir, "firefox.json"), "r", encoding="utf-8") as fh:
            ff2 = json.load(fh)
        self.assertFalse(os.path.exists(ff2["profile"]))

    def test_find_firefox_macos_bundle_fallback_and_target_validation(self):
        # Target validation rejects options, missing user@, whitespace, shell metacharacters
        for bad in ("-oProxyCommand=id", "raspberrypi.local", "pi@host;id", "pi@host name", ""):
            with self.assertRaises(self.mod.LoginError):
                self.mod.validate_target(bad)
        self.assertEqual(
            self.mod.validate_target("pi@198.51.100.42"), "pi@198.51.100.42"
        )
        self.assertEqual(
            self.mod.validate_target("user_1@my-pi.local"), "user_1@my-pi.local"
        )

        # macOS bundle fallback when PATH has no firefox
        fake_bundle = os.path.join(self.tmp, "Firefox.app", "Contents", "MacOS", "firefox")
        os.makedirs(os.path.dirname(fake_bundle))
        _write_exe(fake_bundle, "#!/bin/sh\nexit 0\n")
        old_path = os.environ.get("PATH", "")
        old_plat = self.mod.sys.platform
        try:
            os.environ["PATH"] = self.tmp  # empty of firefox binaries
            self.mod.sys.platform = "darwin"
            self.assertEqual(
                self.mod.find_firefox(macos_candidates=(fake_bundle,)),
                fake_bundle,
            )
            with self.assertRaises(self.mod.LoginError):
                self.mod.find_firefox(macos_candidates=(os.path.join(self.tmp, "missing"),))
        finally:
            os.environ["PATH"] = old_path
            self.mod.sys.platform = old_plat

    def test_setup_sh_configure_login_recommends_tools_login_and_cleans_marker(self):
        fake_home = os.path.join(self.tmp, "setup-home")
        os.makedirs(fake_home)
        _write_exe(
            os.path.join(self.mock_bin, "ip"),
            "#!/bin/sh\necho '3: wlan0    inet 198.51.100.42/24 brd 198.51.100.255 scope global wlan0'\n",
        )
        env = os.environ.copy()
        env["PATH"] = self.mock_bin + os.pathsep + "/usr/bin:/bin"
        env["HOME"] = fake_home
        env["G4_SUDO"] = ""
        res = subprocess.run(
            ["bash", "-c", "source %r\nHOME_IFACE=wlan0\nconfigure_login\n" % SETUP_SH],
            input="skip\n",
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("./tools/login ", res.stdout)
        self.assertIn("@198.51.100.42", res.stdout)
        self.assertIn("Fallback", res.stdout)
        self.assertIn("scp ~/cookies.txt", res.stdout)
        # Waiting marker cleaned up on skip
        self.assertFalse(os.path.exists(os.path.join(fake_home, ".g4-setup-login-waiting")))


if __name__ == "__main__":
    unittest.main()

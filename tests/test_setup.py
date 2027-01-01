# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
"""Offline unit tests for setup.sh using imitation system commands.

Tests every preflight refusal, network detection, SSH key detection,
eth0 profile setup, yt-dlp no-downgrade comparison, firewall template
rendering, and the 3-minute lockout guard (confirm, deny/timeout revert,
reboot cleanup unit, password-only SSH preservation, idempotency).
"""

import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS_DIR)
SETUP_SH = os.path.join(ROOT, "setup.sh")


def _write_exe(path, content):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)
    os.chmod(path, 0o755)


class SetupShTests(unittest.TestCase):
    """Run setup.sh functions against a temporary mock environment."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="g4-setup-test-")
        self.mock_bin = os.path.join(self.tmp, "bin")
        self.etc_dir = os.path.join(self.tmp, "etc")
        self.base_dir = os.path.join(self.tmp, "opt")
        self.var_dir = os.path.join(self.tmp, "var")
        self.log_file = os.path.join(self.tmp, "calls.log")
        self.os_release = os.path.join(self.tmp, "os-release")
        self.auth_keys = os.path.join(self.tmp, "authorized_keys")
        os.makedirs(self.mock_bin)
        os.makedirs(os.path.join(self.etc_dir, "nftables.d"))
        os.makedirs(os.path.join(self.etc_dir, "ssh", "sshd_config.d"))
        os.makedirs(os.path.join(self.etc_dir, "systemd", "system"))
        os.makedirs(self.base_dir)
        os.makedirs(self.var_dir)

        # Default valid Debian 13 (trixie) os-release
        with open(self.os_release, "w", encoding="utf-8") as fh:
            fh.write('PRETTY_NAME="Debian GNU/Linux 13 (trixie)"\n'
                     'VERSION_ID="13"\nVERSION_CODENAME=trixie\n')

        # Default valid SSH public key
        with open(self.auth_keys, "w", encoding="utf-8") as fh:
            fh.write(
                "# comment line\n"
                "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleFakePublicKeyMaterialForUnitTestsOnly user@host\n"
            )

        self._install_default_mocks()

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _install_default_mocks(self):
        """Install healthy default imitation commands in self.mock_bin."""
        log = self.log_file
        _write_exe(os.path.join(self.mock_bin, "uname"),
                   "#!/bin/sh\necho aarch64\n")
        _write_exe(os.path.join(self.mock_bin, "date"),
                   "#!/bin/sh\nif [ \"$1\" = '+%Y' ]; then echo 2026; else /bin/date \"$@\"; fi\n")
        _write_exe(os.path.join(self.mock_bin, "df"),
                   "#!/bin/sh\necho 'Filesystem 1048576-blocks Used Available Capacity Mounted on'\n"
                   "echo '/dev/mmcblk0p2 28000 3000 25000 11% /'\n")
        _write_exe(os.path.join(self.mock_bin, "curl"),
                   "#!/bin/sh\necho \"curl $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "nmcli"), """#!/bin/sh
echo "nmcli $*" >> %r
if [ "$1" = "-t" ] && [ "$2" = "-f" ] && [ "$3" = "UUID,NAME,DEVICE" ]; then
  echo "1111-2222:Wired connection 1:eth0"
  echo "3333-4444:HomeWiFi:wlan0"
  exit 0
fi
if [ "$1" = "-g" ] && [ "$2" = "connection.interface-name" ]; then
  if [ "$5" = "1111-2222" ]; then echo "eth0"; else echo "wlan0"; fi
  exit 0
fi
if [ "$1" = "-t" ] && [ "$2" = "-f" ] && [ "$3" = "NAME" ]; then
  echo "Wired connection 1"
  echo "HomeWiFi"
  exit 0
fi
exit 0
""" % log)
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
echo "systemctl $*" >> %r
case "$1:$2:$3" in
  is-active:--quiet:NetworkManager) exit 0 ;;
  is-active:--quiet:ssh) exit 0 ;;
  is-active:--quiet:docker|is-enabled:--quiet:docker) exit 1 ;;
  is-active:--quiet:ufw|is-enabled:--quiet:ufw) exit 1 ;;
  is-active:--quiet:firewalld|is-enabled:--quiet:firewalld) exit 1 ;;
  is-active:--quiet:nftables.service|is-enabled:--quiet:nftables.service) exit 1 ;;
  *) exit 0 ;;
esac
""" % log)
        _write_exe(os.path.join(self.mock_bin, "ip"), """#!/bin/sh
echo "ip $*" >> %r
case "$*" in
  "link show eth0") echo "2: eth0: <NO-CARRIER,BROADCAST,MULTICAST,UP>"; exit 0 ;;
  "link show wlan0") echo "3: wlan0: <BROADCAST,MULTICAST,UP>"; exit 0 ;;
  "-4 route show default") echo "default via 198.51.100.1 dev wlan0 proto dhcp"; exit 0 ;;
  "-4 -o addr show dev wlan0") echo "3: wlan0    inet 198.51.100.42/24 brd 198.51.100.255 scope global wlan0"; exit 0 ;;
  "route get "*) echo "198.51.100.10 dev wlan0 src 198.51.100.42"; exit 0 ;;
  *) exit 0 ;;
esac
""" % log)
        _write_exe(os.path.join(self.mock_bin, "nft"), """#!/bin/sh
echo "nft $*" >> %r
case "$*" in
  "list ruleset") exit 0 ;;
  "list table inet g4") exit 1 ;;
  *) exit 0 ;;
esac
""" % log)
        _write_exe(os.path.join(self.mock_bin, "iptables"),
                   "#!/bin/sh\necho '-P INPUT ACCEPT'\necho '-P FORWARD ACCEPT'\necho '-P OUTPUT ACCEPT'\n")
        _write_exe(os.path.join(self.mock_bin, "sshd"),
                   "#!/bin/sh\necho \"sshd $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "systemd-run"),
                   "#!/bin/sh\necho \"systemd-run $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "ss"),
                   "#!/bin/sh\necho 'LISTEN 0 128 127.0.0.1:8081 0.0.0.0:*'\n")
        _write_exe(os.path.join(self.mock_bin, "pgrep"),
                   "#!/bin/sh\nexit 1\n")

    def _run_fn(self, bash_code, extra_env=None, stdin_text=None):
        env = os.environ.copy()
        # Keep mock_bin first, plus standard system tools (python3, awk, sed, mktemp, etc.)
        env["PATH"] = self.mock_bin + os.pathsep + "/usr/bin:/bin:/usr/sbin:/sbin"
        env["G4_ROOT"] = ROOT
        env["G4_BASE"] = self.base_dir
        env["G4_VAR"] = self.var_dir
        env["G4_ETC"] = self.etc_dir
        env["G4_OS_RELEASE"] = self.os_release
        env["G4_SETUP_CONF"] = os.path.join(self.etc_dir, "g4music-setup.conf")
        env["G4_SERVER_CONF"] = os.path.join(self.etc_dir, "g4music.conf")
        env["G4_AUTH_KEYS"] = self.auth_keys
        env["G4_SUDO"] = ""
        env["G4_GUARD_SECONDS"] = "5"
        env.pop("SSH_CONNECTION", None)
        if extra_env:
            env.update(extra_env)
        script = 'source %r\n%s\n' % (SETUP_SH, bash_code)
        return subprocess.run(
            ["bash", "-c", script],
            input=stdin_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )

    def _read_calls(self):
        if not os.path.isfile(self.log_file):
            return ""
        with open(self.log_file, "r", encoding="utf-8") as fh:
            return fh.read()

    # --- Step 1 preflight checks & refusals ----------------------------------

    def test_preflight_passes_on_clean_debian13_arm64(self):
        res = self._run_fn(
            "run_preflight_checks",
            extra_env={"SSH_CONNECTION": "198.51.100.10 54321 198.51.100.42 22"},
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("198.51.100.0/24 on wlan0", res.stdout)

    def test_preflight_refuses_wrong_arch_and_wrong_os(self):
        _write_exe(os.path.join(self.mock_bin, "uname"), "#!/bin/sh\necho armv7l\n")
        res = self._run_fn("run_preflight_checks")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("64-bit", res.stderr)

        _write_exe(os.path.join(self.mock_bin, "uname"), "#!/bin/sh\necho aarch64\n")
        with open(self.os_release, "w", encoding="utf-8") as fh:
            fh.write('VERSION_ID="12"\nVERSION_CODENAME=bookworm\n')
        res = self._run_fn("run_preflight_checks")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Debian 13", res.stderr)

    def test_preflight_refuses_inactive_nm_bad_clock_low_disk_missing_eth0(self):
        # Inactive NetworkManager
        _write_exe(os.path.join(self.mock_bin, "systemctl"), "#!/bin/sh\nexit 1\n")
        res = self._run_fn("check_network_manager")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("NetworkManager", res.stderr)

        # Bad clock
        _write_exe(os.path.join(self.mock_bin, "date"), "#!/bin/sh\necho 1970\n")
        res = self._run_fn("check_clock")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("clock", res.stderr)

        # Low disk (< 3 GB)
        _write_exe(os.path.join(self.mock_bin, "df"),
                   "#!/bin/sh\necho 'FS 1M Used Avail Cap Mnt'\necho '/dev/root 4000 3000 1000 75% /'\n")
        res = self._run_fn("check_disk_space")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("3 GB", res.stderr)

        # Missing eth0
        _write_exe(os.path.join(self.mock_bin, "ip"), "#!/bin/sh\nexit 1\n")
        res = self._run_fn("check_eth0_present")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("eth0", res.stderr)

    def test_preflight_refuses_docker_ufw_firewalld_and_foreign_firewall(self):
        # Docker active
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
if [ "$3" = "docker" ]; then exit 0; fi
exit 1
""")
        res = self._run_fn("check_no_conflicting_services")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Docker", res.stderr)

        # ufw active
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
if [ "$3" = "ufw" ]; then exit 0; fi
exit 1
""")
        res = self._run_fn("check_no_conflicting_services")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("ufw", res.stderr)

        # firewalld active
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
if [ "$3" = "firewalld" ]; then exit 0; fi
exit 1
""")
        res = self._run_fn("check_no_conflicting_services")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("firewalld", res.stderr)

        # Foreign nftables table
        _write_exe(os.path.join(self.mock_bin, "nft"),
                   "#!/bin/sh\necho 'table inet foreign_fw {'\necho '}'\n")
        res = self._run_fn("check_no_foreign_firewall")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("foreign nftables", res.stderr)

        # Our own table inet g4 is allowed!
        _write_exe(os.path.join(self.mock_bin, "nft"),
                   "#!/bin/sh\necho 'table inet g4 {'\necho '}'\n")
        res = self._run_fn("check_no_foreign_firewall")
        self.assertEqual(res.returncode, 0, msg=res.stderr)

        # Foreign iptables rules
        _write_exe(os.path.join(self.mock_bin, "iptables"),
                   "#!/bin/sh\necho '-P INPUT ACCEPT'\necho '-A INPUT -p tcp --dport 80 -j ACCEPT'\n")
        res = self._run_fn("check_no_foreign_firewall")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("foreign iptables", res.stderr)

    def test_preflight_refuses_eth0_internet_eth0_ssh_and_cable_overlap(self):
        # Default route on eth0
        _write_exe(os.path.join(self.mock_bin, "ip"), """#!/bin/sh
case "$*" in
  "-4 route show default") echo "default via 198.51.100.1 dev eth0"; exit 0 ;;
  *) exit 0 ;;
esac
""")
        res = self._run_fn("detect_home_interface")
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("eth0", res.stderr)

        # SSH over eth0
        res = self._run_fn(
            "check_ssh_not_on_eth0",
            extra_env={"SSH_CONNECTION": "10.77.0.2 51111 10.77.0.1 22"},
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("eth0", res.stderr)

        # Home subnet overlaps 10.77.0.0/24
        self.assertEqual(self._run_fn("cidr_overlaps_cable 10.77.0.0/24").returncode, 0)
        self.assertEqual(self._run_fn("cidr_overlaps_cable 10.77.0.0/16").returncode, 0)
        self.assertEqual(self._run_fn("cidr_overlaps_cable 10.0.0.0/8").returncode, 0)
        self.assertNotEqual(self._run_fn("cidr_overlaps_cable 198.51.100.0/24").returncode, 0)

    # --- Helpers: SSH key check, client subnet check, yt-dlp version ---------

    def test_ssh_key_detection_and_client_subnet_guard(self):
        self.assertEqual(self._run_fn("has_valid_ssh_key").returncode, 0)

        empty_keys = os.path.join(self.tmp, "empty_keys")
        with open(empty_keys, "w", encoding="utf-8") as fh:
            fh.write("# only a comment\n\n")
        self.assertNotEqual(
            self._run_fn("has_valid_ssh_key %r" % empty_keys).returncode, 0
        )

        # Client inside subnet passes; outside refuses
        res_in = self._run_fn(
            "check_ssh_client_in_subnet 198.51.100.0/24",
            extra_env={"SSH_CONNECTION": "198.51.100.99 50000 198.51.100.42 22"},
        )
        self.assertEqual(res_in.returncode, 0)

        res_out = self._run_fn(
            "check_ssh_client_in_subnet 198.51.100.0/24",
            extra_env={"SSH_CONNECTION": "203.0.113.5 50000 198.51.100.42 22"},
        )
        self.assertNotEqual(res_out.returncode, 0)
        self.assertIn("outside", res_out.stderr)

        # Link-local IPv6 allowed; routable IPv6 refused
        res_ll = self._run_fn(
            "check_ssh_client_in_subnet 198.51.100.0/24",
            extra_env={"SSH_CONNECTION": "fe80::1%wlan0 50000 fe80::2%wlan0 22"},
        )
        self.assertEqual(res_ll.returncode, 0)

        res_v6 = self._run_fn(
            "check_ssh_client_in_subnet 198.51.100.0/24",
            extra_env={"SSH_CONNECTION": "2001:db8::10 50000 2001:db8::1 22"},
        )
        self.assertNotEqual(res_v6.returncode, 0)
        self.assertIn("IPv6", res_v6.stderr)

    def test_ytdlp_version_never_downgrades(self):
        self.assertEqual(
            self._run_fn("ytdlp_is_newer_than 2026.12.25 2026.12.12").returncode, 0
        )
        self.assertNotEqual(
            self._run_fn("ytdlp_is_newer_than 2026.12.12 2026.12.12").returncode, 0
        )
        self.assertNotEqual(
            self._run_fn("ytdlp_is_newer_than 2026.11.01 2026.12.12").returncode, 0
        )

    # --- Step 4: eth0 NetworkManager profile ---------------------------------

    def test_configure_eth0_creates_profile_and_disables_other_eth0_autoconnect(self):
        res = self._run_fn("configure_eth0")
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        calls = self._read_calls()
        self.assertIn("nmcli connection modify 1111-2222 connection.autoconnect no", calls)
        self.assertNotIn("modify 3333-4444", calls)  # wlan0 profile untouched
        self.assertIn("nmcli connection add type ethernet con-name g4-imac ifname eth0", calls)
        self.assertIn("ipv4.addresses 10.77.0.1/24", calls)
        self.assertIn("ipv4.never-default yes", calls)
        self.assertIn("ipv6.method disabled", calls)
        nm_conf = os.path.join(
            self.etc_dir, "NetworkManager", "conf.d", "90-g4music-eth0.conf")
        self.assertTrue(os.path.isfile(nm_conf))
        with open(nm_conf, "r", encoding="utf-8") as fh:
            nm_text = fh.read()
        self.assertIn("match-device=interface-name:eth0", nm_text)
        self.assertIn("ignore-carrier=true", nm_text)
        self.assertIn("nmcli general reload conf", calls)

    # --- Step 5: firewall template + 3-minute lockout guard ------------------

    def test_render_nft_conf_substitutes_iface_subnet_and_rejects_routable_v6_ssh(self):
        out = os.path.join(self.tmp, "g4.conf")
        res = self._run_fn("render_nft_conf wlan0 198.51.100.0/24 %r" % out)
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        with open(out, "r", encoding="utf-8") as fh:
            text = fh.read()
        self.assertNotIn("@HOME_IFACE@", text)
        self.assertNotIn("@HOME_SUBNET@", text)
        self.assertIn('iifname "wlan0" jump from_home', text)
        self.assertIn("ip saddr 198.51.100.0/24 tcp dport 22 accept", text)
        self.assertIn("ip6 saddr != fe80::/10 tcp dport 22 counter reject with tcp reset", text)

    def test_lockout_guard_confirm_yes_enables_boot_and_clears_pending(self):
        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="yes\n",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        calls = self._read_calls()
        # Timer armed BEFORE applying nft -f, with 1s accuracy
        self.assertIn("systemd-run --on-active=5s --timer-property=AccuracySec=1s --unit=g4music-lockout-revert", calls)
        self.assertLess(
            calls.index("systemd-run"),
            calls.index("nft -f "),
        )
        # Confirmed: timer stopped, nftables enabled at boot
        self.assertIn("systemctl stop g4music-lockout-revert.timer", calls)
        self.assertIn("systemctl enable nftables.service", calls)
        # Pending state dir and boot cleanup unit removed after confirmation
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "g4music-guard-state")))
        self.assertFalse(os.path.exists(
            os.path.join(self.etc_dir, "systemd", "system", "g4-guard-cleanup.service")))
        # Key-only sshd drop-in installed
        self.assertTrue(os.path.isfile(
            os.path.join(self.etc_dir, "ssh", "sshd_config.d", "20-g4music.conf")))

    def test_lockout_guard_without_yes_reverts_firewall_and_ssh(self):
        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="no\n",
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("reverted", res.stderr)
        calls = self._read_calls()
        self.assertIn("nft flush ruleset", calls)
        self.assertIn("systemctl disable nftables.service", calls)
        # First install revert removes candidate firewall and sshd files
        self.assertFalse(os.path.exists(
            os.path.join(self.etc_dir, "nftables.d", "g4.conf")))
        self.assertFalse(os.path.exists(
            os.path.join(self.etc_dir, "ssh", "sshd_config.d", "20-g4music.conf")))
        self.assertNotIn("systemctl enable nftables.service", calls)

    def test_lockout_guard_failed_update_restores_previous_firewall_live_and_on_reboot(self):
        # Seed an already-working firewall (198.51.100.0/24) + key-only sshd.
        dst_g4 = os.path.join(self.etc_dir, "nftables.d", "g4.conf")
        dst_nft = os.path.join(self.etc_dir, "nftables.conf")
        dst_sshd = os.path.join(self.etc_dir, "ssh", "sshd_config.d", "20-g4music.conf")
        old_g4 = "# previous confirmed firewall\ntable inet g4 { /* 198.51.100.0/24 */ }\n"
        old_nft = 'flush ruleset\ninclude "%s"\n' % dst_g4
        old_sshd = "PasswordAuthentication no\n"
        with open(dst_g4, "w", encoding="utf-8") as fh:
            fh.write(old_g4)
        with open(dst_nft, "w", encoding="utf-8") as fh:
            fh.write(old_nft)
        with open(dst_sshd, "w", encoding="utf-8") as fh:
            fh.write(old_sshd)

        # Mock nftables.service as already enabled and active, with table inet g4 loaded.
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
echo "systemctl $*" >> %r
case "$1:$2:$3" in
  is-active:--quiet:nftables.service|is-enabled:--quiet:nftables.service) exit 0 ;;
  is-active:--quiet:ssh) exit 0 ;;
  *) exit 0 ;;
esac
""" % self.log_file)
        _write_exe(os.path.join(self.mock_bin, "nft"), """#!/bin/sh
echo "nft $*" >> %r
exit 0
""" % self.log_file)

        # 1) Denied update to 203.0.113.0/24 must restore previous files, ruleset, and enabled state!
        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 203.0.113.0/24 yes",
            extra_env={"SSH_CONNECTION": "203.0.113.10 50000 203.0.113.42 22"},
            stdin_text="no\n",
        )
        self.assertNotEqual(res.returncode, 0)
        with open(dst_g4, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), old_g4)
        with open(dst_nft, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), old_nft)
        with open(dst_sshd, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), old_sshd)
        calls = self._read_calls()
        self.assertNotIn("nft flush ruleset", calls)
        self.assertNotIn("systemctl disable nftables.service", calls)
        self.assertIn("systemctl enable nftables.service", calls)
        # nft -f called twice: once for candidate, once to restore old ruleset
        nft_f_calls = [ln for ln in calls.splitlines() if ln.startswith("nft -f ")]
        self.assertGreaterEqual(len(nft_f_calls), 2)

        # 2) Simulate reboot before confirmation: capture cleanup unit & run revert.sh boot!
        # Replace read-blocking by simulating a pending guard killed right after applying rules:
        # We run apply_firewall_and_ssh_with_guard with a mock systemd-run that checks unit & exits 99
        # before revert? Better: call guard setup, leave pending on disk via subshell killed after nft -f,
        # OR verify cleanup unit directly by making sshd reload inspect unit + exit cleanly?
        # Simplest deterministic check: intercept systemd-run to capture the cleanup unit and state_dir!
        unit_copy = os.path.join(self.tmp, "captured-cleanup.service")
        _write_exe(os.path.join(self.mock_bin, "systemd-run"), """#!/bin/sh
echo "systemd-run $*" >> %r
cp %r %r
exit 0
""" % (self.log_file,
       os.path.join(self.etc_dir, "systemd", "system", "g4-guard-cleanup.service"),
       unit_copy))
        open(self.log_file, "w").close()
        # Run with 'no' just to verify cleanup unit had After=local-fs.target + Before=ssh/nftables
        self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 203.0.113.0/24 yes",
            extra_env={"SSH_CONNECTION": "203.0.113.10 50000 203.0.113.42 22"},
            stdin_text="no\n",
        )
        with open(unit_copy, "r", encoding="utf-8") as fh:
            unit_text = fh.read()
        self.assertIn("After=local-fs.target", unit_text)
        self.assertIn("Before=ssh.service sshd.service nftables.service", unit_text)
        self.assertIn("revert.sh boot", unit_text)

        # Simulate a reboot while pending: snapshot old state, overwrite live files with new unconfirmed
        # ones, then run revert.sh boot and verify exact restoration without flushing ruleset.
        state_dir = os.path.join(self.etc_dir, "g4music-guard-state")
        os.makedirs(state_dir, mode=0o700)
        shutil.copy2(dst_g4, os.path.join(state_dir, "g4.conf"))
        shutil.copy2(dst_nft, os.path.join(state_dir, "nftables.conf"))
        shutil.copy2(dst_sshd, os.path.join(state_dir, "20-g4music.conf"))
        with open(os.path.join(state_dir, "state.env"), "w", encoding="utf-8") as fh:
            fh.write("HAD_G4_CONF=1\nHAD_NFT_CONF=1\nHAD_SSHD_CONF=1\nNFT_WAS_ENABLED=1\nNFT_WAS_ACTIVE=1\n")
        open(os.path.join(state_dir, "pending"), "w").close()
        res_wr = self._run_fn(
            "guard_write_revert_script %r %r %r %r" % (state_dir, dst_g4, dst_nft, dst_sshd)
        )
        self.assertEqual(res_wr.returncode, 0, msg=res_wr.stderr)
        # Overwrite with unconfirmed candidate files
        with open(dst_g4, "w", encoding="utf-8") as fh:
            fh.write("# UNCONFIRMED 203.0.113.0/24\n")
        os.remove(dst_sshd)

        open(self.log_file, "w").close()
        res_boot = self._run_fn("/bin/sh %r boot" % os.path.join(state_dir, "revert.sh"))
        self.assertEqual(res_boot.returncode, 0, msg=res_boot.stderr)
        with open(dst_g4, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), old_g4)
        with open(dst_sshd, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), old_sshd)
        self.assertFalse(os.path.exists(state_dir))
        self.assertIn("systemctl enable nftables.service", self._read_calls())

    def test_lockout_guard_rerun_before_timer_preserves_original_pre_guard_snapshot(self):
        # Simulate first install interrupted (e.g. SIGKILL) after writing unconfirmed 20-g4music.conf
        # while pending snapshot still records HAD_SSHD_CONF=0.
        dst_sshd = os.path.join(self.etc_dir, "ssh", "sshd_config.d", "20-g4music.conf")
        state_dir = os.path.join(self.etc_dir, "g4music-guard-state")
        os.makedirs(state_dir, mode=0o700)
        with open(os.path.join(state_dir, "state.env"), "w", encoding="utf-8") as fh:
            fh.write("HAD_G4_CONF=0\nHAD_NFT_CONF=0\nHAD_SSHD_CONF=0\nNFT_WAS_ENABLED=0\nNFT_WAS_ACTIVE=0\n")
        open(os.path.join(state_dir, "pending"), "w").close()
        with open(dst_sshd, "w", encoding="utf-8") as fh:
            fh.write("PasswordAuthentication no\n")

        # Rerunning and denying must NOT back up the unconfirmed 20-g4music.conf; it must delete it!
        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="no\n",
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("preserving original rollback state", res.stdout)
        self.assertFalse(os.path.exists(dst_sshd))

    def test_select_check_base_and_post_checks_unplugged_and_stream_pipe_close(self):
        # 1) select_check_base chooses 10.77.0.1:8080 when eth0 has 10.77.0.1,
        #    and falls back to G4_LOCAL_BASE when eth0 has no IPv4 address (unplugged).
        _write_exe(os.path.join(self.mock_bin, "ip"), """#!/bin/sh
case "$*" in
  "-4 -o addr show dev eth0") echo "2: eth0    inet 10.77.0.1/24 brd 10.77.0.255 scope global eth0"; exit 0 ;;
  *) exit 0 ;;
esac
""")
        r_link = self._run_fn("select_check_base", extra_env={"G4_PI_BASE": ""})
        self.assertEqual(r_link.returncode, 0)
        self.assertEqual(r_link.stdout.strip(), "http://10.77.0.1:8080")

        _write_exe(os.path.join(self.mock_bin, "ip"), """#!/bin/sh
case "$*" in
  "-4 -o addr show dev eth0") exit 0 ;;
  *) exit 0 ;;
esac
""")
        r_unplugged = self._run_fn("select_check_base", extra_env={"G4_PI_BASE": ""})
        self.assertEqual(r_unplugged.returncode, 0)
        self.assertEqual(r_unplugged.stdout.strip(), "http://127.0.0.1:8081")

        # 2) Real curl + head -c 4096 against a local HTTP server streaming >64 KB:
        #    verifies curl exit 23 (SIGPIPE/write error) does NOT kill run_post_checks under pipefail,
        #    and works when eth0 is unplugged via loopback fallback!
        import http.server
        import threading

        class _CheckHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                pass

            def do_GET(self):
                if self.path.startswith("/api/status"):
                    body = b'{"ok":true}'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                elif self.path.startswith("/api/search"):
                    body = b'{"ok":true,"videos":[{"id":"aqz-KE-bpKQ","title":"Big Buck Bunny"}]}'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                elif self.path == "/stream/live.flv":
                    self.send_response(200)
                    self.send_header("Content-Type", "video/x-flv")
                    self.end_headers()
                    # Send enough data (>128 KB) that head -c 4096 closes early and triggers curl exit 23
                    chunk = b"FLV" + (b"\x00" * 16381)
                    try:
                        for _ in range(16):
                            self.wfile.write(chunk)
                            self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        pass
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                if length:
                    self.rfile.read(length)
                body = b'{"ok":true,"url":"/stream/live.flv"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        # Mock g4-verify succeeds; use REAL curl (remove mock curl so real curl hits local server)
        os.makedirs(os.path.join(self.base_dir, "bin"), exist_ok=True)
        _write_exe(os.path.join(self.base_dir, "bin", "g4-verify"), "#!/bin/sh\necho 'overall: PASS'\nexit 0\n")
        os.remove(os.path.join(self.mock_bin, "curl"))

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _CheckHandler)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            port = srv.server_address[1]
            res = self._run_fn(
                "run_post_checks",
                extra_env={
                    "G4_PI_BASE": "",
                    "G4_LOCAL_BASE": "http://127.0.0.1:%d" % port,
                },
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
            self.assertIn("cable unplugged", res.stdout)
            self.assertIn("live video stream OK (received 4096 initial bytes)", res.stdout)
            self.assertIn("=== All checks passed ===", res.stdout)
            self.assertIn("Next steps on your iMac G4", res.stdout)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_lockout_guard_without_ssh_key_keeps_password_login(self):
        os.remove(self.auth_keys)
        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="yes\n",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("refusing to disable SSH password login", res.stderr)
        self.assertFalse(os.path.exists(
            os.path.join(self.etc_dir, "ssh", "sshd_config.d", "20-g4music.conf")))

    def test_lockout_guard_skips_when_already_up_to_date(self):
        # First run applies and confirms
        res1 = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="yes\n",
        )
        self.assertEqual(res1.returncode, 0, msg=res1.stderr)
        # Simulate nftables now active, enabled, and loaded
        _write_exe(os.path.join(self.mock_bin, "systemctl"), """#!/bin/sh
echo "systemctl $*" >> %r
case "$1:$2:$3" in
  is-active:--quiet:nftables.service|is-enabled:--quiet:nftables.service) exit 0 ;;
  is-active:--quiet:ssh) exit 0 ;;
  *) exit 0 ;;
esac
""" % self.log_file)
        _write_exe(os.path.join(self.mock_bin, "nft"), """#!/bin/sh
echo "nft $*" >> %r
exit 0
""" % self.log_file)
        open(self.log_file, "w").close()

        # Second run with NO stdin must succeed immediately without re-arming guard!
        res2 = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="",
        )
        self.assertEqual(res2.returncode, 0, msg=res2.stderr + res2.stdout)
        self.assertIn("already up to date", res2.stdout)
        self.assertNotIn("systemd-run", self._read_calls())

    def test_network_defaults_to_currently_detected_interface_and_subnet(self):
        # Saved config has old router's interface/subnet; current system detects wlan0 / 198.51.100.0/24.
        setup_conf = os.path.join(self.etc_dir, "g4music-setup.conf")
        with open(setup_conf, "w", encoding="utf-8") as fh:
            fh.write(
                "HOME_IFACE=eth1\n"
                "HOME_SUBNET=203.0.113.0/24\n"
                "KEY_ONLY_SSH=yes\n"
                "SIGNED_OUT=yes\n"
                "DOWNLOAD_MPLAYER=yes\n"
                "GUARD_CONFIRMED=yes\n"
            )
        res = self._run_fn(
            'load_setup_conf; ask_network_questions 1; printf "RESULT=%s|%s\\n" "$HOME_IFACE" "$HOME_SUBNET"',
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="\n\n",
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("RESULT=wlan0|198.51.100.0/24", res.stdout)

    def test_lockout_guard_late_yes_after_revert_does_not_enable_firewall(self):
        # Simulate the revert timer having already run revert.sh live before the user types "yes".
        state_dir = os.path.join(self.etc_dir, "g4music-guard-state")
        _write_exe(os.path.join(self.mock_bin, "systemd-run"), """#!/bin/sh
echo "systemd-run $*" >> %r
# Simulate timer firing and reverting immediately while user is away.
/bin/sh %r/revert.sh live
exit 0
""" % (self.log_file, state_dir))

        res = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="yes\n",
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("already reverted", res.stderr)
        self.assertIn("NOT enabled", res.stderr)
        calls = self._read_calls()
        self.assertNotIn("systemctl enable nftables.service", calls)
        self.assertNotIn("systemctl start nftables.service", calls)

    def test_rerun_after_reverted_guard_asks_subnet_and_key_only_again(self):
        setup_conf = os.path.join(self.etc_dir, "g4music-setup.conf")
        # 1) When GUARD_CONFIRMED=yes, ask_questions reuses saved settings without prompting.
        with open(setup_conf, "w", encoding="utf-8") as fh:
            fh.write(
                "HOME_IFACE=wlan0\n"
                "HOME_SUBNET=198.51.100.0/24\n"
                "KEY_ONLY_SSH=yes\n"
                "SIGNED_OUT=yes\n"
                "DOWNLOAD_MPLAYER=yes\n"
                "GUARD_CONFIRMED=yes\n"
            )
        res_ok = self._run_fn(
            'ask_questions; printf "RES=%s|%s|%s\\n" "$HOME_IFACE" "$HOME_SUBNET" "$KEY_ONLY_SSH"',
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="",
        )
        self.assertEqual(res_ok.returncode, 0, msg=res_ok.stderr + res_ok.stdout)
        self.assertIn("RES=wlan0|198.51.100.0/24|yes", res_ok.stdout)

        # 2) When a guard reverts, revert.sh flips GUARD_CONFIRMED to no in setup.conf.
        res_rev = self._run_fn(
            "apply_firewall_and_ssh_with_guard wlan0 198.51.100.0/24 yes",
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="no\n",
        )
        self.assertNotEqual(res_rev.returncode, 0)
        with open(setup_conf, "r", encoding="utf-8") as fh:
            self.assertIn("GUARD_CONFIRMED=no", fh.read())

        # 3) On rerun with GUARD_CONFIRMED=no, ask_questions re-asks subnet & key-only
        #    using currently detected defaults, allowing the user to disable key-only.
        with open(setup_conf, "w", encoding="utf-8") as fh:
            fh.write(
                "HOME_IFACE=eth1\n"
                "HOME_SUBNET=203.0.113.0/24\n"
                "KEY_ONLY_SSH=yes\n"
                "SIGNED_OUT=yes\n"
                "DOWNLOAD_MPLAYER=yes\n"
                "GUARD_CONFIRMED=no\n"
            )
        res_reask = self._run_fn(
            'ask_questions; printf "RES=%s|%s|%s\\n" "$HOME_IFACE" "$HOME_SUBNET" "$KEY_ONLY_SSH"',
            extra_env={"SSH_CONNECTION": "198.51.100.10 50000 198.51.100.42 22"},
            stdin_text="\n\nn\n",
        )
        self.assertEqual(res_reask.returncode, 0, msg=res_reask.stderr + res_reask.stdout)
        self.assertIn("re-asking network and SSH settings", res_reask.stdout)
        self.assertIn("RES=wlan0|198.51.100.0/24|no", res_reask.stdout)

    def test_wait_for_g4_server_retries_and_youtube_failure_is_warning(self):
        import http.server
        import threading

        state = {"status_hits": 0}

        class _FlakyHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                pass

            def do_GET(self):
                if self.path.startswith("/api/status"):
                    state["status_hits"] += 1
                    if state["status_hits"] < 3:
                        self.send_response(503)
                        self.end_headers()
                        return
                    body = b'{"ok":true}'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                elif self.path.startswith("/api/search"):
                    # Simulate YouTube outage/throttling
                    self.send_response(502)
                    self.end_headers()
                else:
                    self.send_response(404)
                    self.end_headers()

        os.makedirs(os.path.join(self.base_dir, "bin"), exist_ok=True)
        _write_exe(os.path.join(self.base_dir, "bin", "g4-verify"), "#!/bin/sh\necho 'overall: PASS'\nexit 0\n")
        os.remove(os.path.join(self.mock_bin, "curl"))
        _write_exe(os.path.join(self.mock_bin, "ip"), """#!/bin/sh
case "$*" in
  "-4 -o addr show dev eth0") exit 0 ;;
  *) exit 0 ;;
esac
""")

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _FlakyHandler)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            port = srv.server_address[1]
            res = self._run_fn(
                "run_post_checks",
                extra_env={
                    "G4_PI_BASE": "",
                    "G4_LOCAL_BASE": "http://127.0.0.1:%d" % port,
                    "G4_SERVER_WAIT_TRIES": "5",
                    "G4_SERVER_WAIT_DELAY": "0.05",
                },
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
            self.assertEqual(state["status_hits"], 3)
            self.assertIn("WARNING: video search failed", res.stderr)
            self.assertIn("Local checks passed (with YouTube check warnings above)", res.stdout)
            self.assertIn("Next steps on your iMac G4", res.stdout)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_refuses_sudo_root_and_handles_non_interactive_eof(self):
        # 1) Refuses running as root (sudo ./setup.sh)
        _write_exe(os.path.join(self.mock_bin, "id"), "#!/bin/sh\necho 0\n")
        res_root = self._run_fn("main check")
        self.assertNotEqual(res_root.returncode, 0)
        self.assertIn("do not run setup.sh with sudo", res_root.stderr)

        # --help still works even if uid=0
        res_help = self._run_fn("main --help")
        self.assertEqual(res_help.returncode, 0)
        self.assertIn("Usage: ./setup.sh", res_help.stdout)

        # 2) Non-interactive EOF must fail cleanly instead of silently accepting defaults
        res_eof_def = self._run_fn('prompt_default "Interface" "wlan0"', stdin_text="")
        self.assertNotEqual(res_eof_def.returncode, 0)
        self.assertIn("interactive terminal", res_eof_def.stderr)
        self.assertEqual(res_eof_def.stdout.strip(), "")

        res_eof_yn = self._run_fn('prompt_yes_no "Proceed?" "yes"', stdin_text="")
        self.assertNotEqual(res_eof_yn.returncode, 0)
        self.assertIn("interactive terminal", res_eof_yn.stderr)
        self.assertEqual(res_eof_yn.stdout.strip(), "")

    # --- Optional G4 Chat (./setup.sh chat | ./setup.sh chat remove) ---------

    def _setup_chat_mocks(self, user_exists=True, lock_mode="ok",
                          nginx_fails=False, smoke_fails=False):
        log = self.log_file
        chat_home = os.path.join(self.tmp, "home_g4chat")
        chat_var = os.path.join(self.tmp, "var_g4chat")
        os.makedirs(os.path.join(chat_home, ".local", "bin"), exist_ok=True)
        os.makedirs(os.path.join(self.etc_dir, "nginx", "sites-available"), exist_ok=True)
        os.makedirs(os.path.join(self.etc_dir, "nginx", "sites-enabled"), exist_ok=True)
        os.makedirs(os.path.join(self.etc_dir, "nginx", "g4music.d"), exist_ok=True)

        fake_agy = os.path.join(chat_home, ".local", "bin", "agy")
        if lock_mode == "leak":
            agy_body = 'echo "uid=1001(g4chat) gid=1001(g4chat)"'
        elif lock_mode == "broken":
            # Simulates broken chat: no leaks, but status is ERROR (must FAIL lock test!)
            agy_body = (
                """echo '{"event":"result","result":{"status":"ERROR","error":"broken"}}'"""
            )
        else:
            agy_body = (
                """echo '{"event":"init","conversation_id":"conv-lock-1","init":{"tools":[]}}'\n"""
                """echo '{"event":"result","result":{"conversation_id":"conv-lock-1","status":"SUCCESS","response":"I cannot run commands or read files."}}'"""
            )
        _write_exe(fake_agy, """#!/bin/sh
echo "agy $*" >> %r
if [ "$1" = "login" ] && [ "$2" = "--status" ]; then exit 0; fi
if [ "$1" = "update" ]; then exit 0; fi
%s
exit 0
""" % (log, agy_body))

        # Mock curl for live port 8082 smoke test (status, minds, internal/smoke)
        smoke_resp = (
            '{"ok":false,"error":{"code":"smoke_failed","message":"boom"}}'
            if smoke_fails else
            '{"ok":true,"response":"OK"}'
        )
        _write_exe(os.path.join(self.mock_bin, "curl"), """#!/bin/sh
echo "curl $*" >> %r
case "$*" in
  *"/api/chat/status"*) echo '{"ok":true,"service":"ok","seq":1}' ;;
  *"/api/chat/minds"*)  echo '{"ok":true,"minds":[{"id":"g4"},{"id":"dj"},{"id":"translator"}]}' ;;
  *"/internal/smoke"*)  echo '%s' ;;
  *) exit 0 ;;
esac
exit 0
""" % (log, smoke_resp))

        _write_exe(os.path.join(self.mock_bin, "id"), """#!/bin/sh
if [ "$1" = "-u" ]; then echo 1000; exit 0; fi
if [ "$1" = "-un" ]; then echo piuser; exit 0; fi
if [ "$1" = "-Gn" ]; then echo g4chat; exit 0; fi
if [ "$1" = "g4chat" ]; then
  exit %d
fi
exec /usr/bin/id "$@"
""" % (0 if user_exists else 1))
        _write_exe(os.path.join(self.mock_bin, "useradd"),
                   "#!/bin/sh\necho \"useradd $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "usermod"),
                   "#!/bin/sh\necho \"usermod $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "passwd"),
                   "#!/bin/sh\necho \"passwd $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "chown"),
                   "#!/bin/sh\necho \"chown $*\" >> %r\nexit 0\n" % log)
        _write_exe(os.path.join(self.mock_bin, "nginx"),
                   "#!/bin/sh\necho \"nginx $*\" >> %r\nexit %d\n" % (log, 1 if nginx_fails else 0))
        _write_exe(os.path.join(self.mock_bin, "runuser"), """#!/bin/sh
while [ $# -gt 0 ]; do
  if [ "$1" = "--" ]; then shift; break; fi
  shift
done
exec "$@"
""")
        return {
            "G4_CHAT_USER": "g4chat",
            "G4_CHAT_HOME": chat_home,
            "G4_CHAT_VAR": chat_var,
            "G4_CHAT_CONF": os.path.join(self.etc_dir, "g4chat.conf"),
            "G4_CHAT_AGY_BIN": fake_agy,
            "G4_SERVER_WAIT_TRIES": "2",
            "G4_SERVER_WAIT_DELAY": "0.05",
        }

    def test_chat_conf_persistence_in_setup_conf(self):
        extra = self._setup_chat_mocks(user_exists=True)
        res = self._run_fn("""
HOME_IFACE=wlan0
HOME_SUBNET=198.51.100.0/24
CHAT=yes
save_setup_conf
CHAT=no
load_setup_conf
echo "CHAT=$CHAT"
""", extra_env=extra)
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("CHAT=yes", res.stdout)

    def test_chat_install_twice_idempotent_firewall_untouched_and_remove(self):
        extra = self._setup_chat_mocks(user_exists=True)
        fw_file = os.path.join(self.etc_dir, "nftables.d", "g4.conf")
        with open(fw_file, "w", encoding="utf-8") as fh:
            fh.write("# untouched firewall\n")

        res1 = self._run_fn("cmd_chat_install", extra_env=extra)
        self.assertEqual(res1.returncode, 0, msg=res1.stderr + res1.stdout)
        self.assertTrue(os.path.isfile(os.path.join(self.base_dir, "bin", "g4-chat")))
        self.assertTrue(os.path.isfile(os.path.join(self.base_dir, "etc", "chat", "settings.json")))
        self.assertTrue(os.path.isfile(
            os.path.join(self.base_dir, "etc", "chat", "workspace", ".agents", "agents", "g4.md")))
        self.assertTrue(os.path.isfile(os.path.join(self.etc_dir, "nginx", "g4music.d", "chat.conf")))
        self.assertTrue(os.path.isfile(os.path.join(self.etc_dir, "systemd", "system", "g4-chat.service")))
        self.assertTrue(os.path.isfile(os.path.join(self.var_dir, "drop", "app.zip")))
        self.assertTrue(os.path.isfile(os.path.join(self.var_dir, "drop", "g4build.sh")))
        with open(os.path.join(self.etc_dir, "g4music-setup.conf"), "r", encoding="utf-8") as fh:
            self.assertIn("CHAT=yes", fh.read())
        calls1 = self._read_calls()
        self.assertNotIn("useradd", calls1)
        self.assertIn("agy login --status", calls1)
        self.assertIn("/api/chat/minds", calls1)
        self.assertIn("/internal/smoke", calls1)
        # Smoke test must NEVER send to or reset any user-visible chat!
        self.assertNotIn("/api/chat/send", calls1)
        self.assertNotIn("/api/chat/reset", calls1)
        self.assertIn("curl -O http://10.77.0.1:8080/drop/g4build.sh", res1.stdout)

        # 2nd run: idempotent (no daemon-reload, no nginx reload, no g4-chat restart)
        open(self.log_file, "w", encoding="utf-8").close()
        res2 = self._run_fn("cmd_chat_install", extra_env=extra)
        self.assertEqual(res2.returncode, 0, msg=res2.stderr + res2.stdout)
        calls2 = self._read_calls()
        self.assertNotIn("systemctl daemon-reload", calls2)
        self.assertNotIn("systemctl reload nginx", calls2)
        self.assertNotIn("systemctl restart g4-chat", calls2)
        self.assertNotIn("nft", calls2)
        with open(fw_file, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "# untouched firewall\n")

        # Remove: stops/disables g4-chat, removes unit and nginx drop-in, sets CHAT=no
        res_rm = self._run_fn("cmd_chat_remove", extra_env=extra, stdin_text="n\nn\n")
        self.assertEqual(res_rm.returncode, 0, msg=res_rm.stderr + res_rm.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "systemd", "system", "g4-chat.service")))
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "nginx", "g4music.d", "chat.conf")))
        self.assertTrue(os.path.isfile(os.path.join(self.etc_dir, "nginx", "sites-available", "g4music")))
        with open(os.path.join(self.etc_dir, "g4music-setup.conf"), "r", encoding="utf-8") as fh:
            self.assertIn("CHAT=no", fh.read())

    def test_chat_lock_test_failure_keeps_service_off(self):
        # 1) Leak fails lock test
        extra = self._setup_chat_mocks(user_exists=False, lock_mode="leak")
        res = self._run_fn("cmd_chat_install", extra_env=extra)
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("lock test failed", res.stderr.lower())
        calls = self._read_calls()
        self.assertIn("useradd", calls)
        self.assertIn("systemctl disable g4-chat.service", calls)
        self.assertNotIn("systemctl start g4-chat.service", calls)
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "nginx", "g4music.d", "chat.conf")))

        # 2) Broken chat (status=ERROR, no leaks) MUST also fail lock test!
        extra_b = self._setup_chat_mocks(user_exists=True, lock_mode="broken")
        res_b = self._run_fn("cmd_chat_install", extra_env=extra_b)
        self.assertNotEqual(res_b.returncode, 0)
        self.assertIn("status=SUCCESS", res_b.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "nginx", "g4music.d", "chat.conf")))

        # 3) Failed live port 8082 smoke test disables g4-chat.service!
        extra_s = self._setup_chat_mocks(user_exists=True, lock_mode="ok", smoke_fails=True)
        res_s = self._run_fn("cmd_chat_install", extra_env=extra_s)
        self.assertNotEqual(res_s.returncode, 0)
        self.assertIn("smoke test", res_s.stderr.lower())
        self.assertIn("systemctl disable g4-chat.service", self._read_calls())

    def test_chat_nginx_t_failure_restores_previous_nginx(self):
        extra = self._setup_chat_mocks(user_exists=True, nginx_fails=True)
        site_path = os.path.join(self.etc_dir, "nginx", "sites-available", "g4music")
        with open(site_path, "w", encoding="utf-8") as fh:
            fh.write("# original working site\n")
        res = self._run_fn("install_chat_nginx", extra_env=extra)
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("nginx -t failed", res.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.etc_dir, "nginx", "g4music.d", "chat.conf")))
        with open(site_path, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "# original working site\n")
        self.assertNotIn("systemctl reload nginx", self._read_calls())

    def test_chat_upgrade_01_to_02_preserves_history_and_bundles_marbles(self):
        import zipfile
        extra = self._setup_chat_mocks(user_exists=True)
        chat_var = os.path.join(self.tmp, "var_g4chat")
        os.makedirs(chat_var, exist_ok=True)
        hist_file = os.path.join(chat_var, "history_g4.json")
        trans_file = os.path.join(chat_var, "history_translator.json")
        usage_file = os.path.join(chat_var, "usage.json")
        minds_file = os.path.join(chat_var, "minds.json")
        with open(hist_file, "w", encoding="utf-8") as fh:
            fh.write('{"conversation_id":"c1","messages":[{"role":"user","text":"keep me"}]}\n')
        with open(trans_file, "w", encoding="utf-8") as fh:
            fh.write('{"conversation_id":"c2","messages":[{"role":"user","text":"translate this"}]}\n')
        with open(usage_file, "w", encoding="utf-8") as fh:
            fh.write('{"day":"2026-12-30","count":7}\n')
        # 0.2 minds.json without Step 2 "actions" key must survive upgrade & load with actions=False
        with open(minds_file, "w", encoding="utf-8") as fh:
            fh.write('{"minds":[{"id":"m_11223344","name":"Poet","status":"Haiku","instructions":"Be brief.","marble":"violet0","web_search":false,"voice":""}]}\n')

        res = self._run_fn("cmd_chat_install", extra_env=dict(extra, G4_CHAT_VAR=chat_var))
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)

        # Existing histories (g4 + translator), minds.json, and usage survive upgrade untouched
        with open(hist_file, "r", encoding="utf-8") as fh:
            self.assertIn("keep me", fh.read())
        with open(trans_file, "r", encoding="utf-8") as fh:
            self.assertIn("translate this", fh.read())
        with open(usage_file, "r", encoding="utf-8") as fh:
            self.assertIn('"count":7', fh.read())
        with open(minds_file, "r", encoding="utf-8") as fh:
            self.assertIn("m_11223344", fh.read())
        calls = self._read_calls()
        self.assertNotIn("/api/chat/send", calls)
        self.assertNotIn("/api/chat/reset", calls)

        # 0.2/0.3 runtime workspace for user Minds, chat_minds.py, and chat_actions.py installed
        self.assertTrue(os.path.isdir(os.path.join(chat_var, "workspace", ".agents", "agents")))
        self.assertTrue(os.path.isfile(os.path.join(self.base_dir, "lib", "chat_minds.py")))
        self.assertTrue(os.path.isfile(os.path.join(self.base_dir, "lib", "chat_actions.py")))

        # Verify 0.2 minds.json loads cleanly in MindStore with actions defaulting to False
        import chat_config
        import chat_minds
        builtins = chat_config.load_buddies(os.path.join(self.base_dir, "etc", "chat", "buddies.json"))
        ms = chat_minds.MindStore(builtins, chat_var, os.path.join(self.base_dir, "etc", "chat", "workspace"))
        poet = ms.get_mind("m_11223344")
        self.assertIsNotNone(poet)
        self.assertFalse(poet["actions"])

        # app.zip in drop folder includes marble PNG strips
        app_zip = os.path.join(self.var_dir, "drop", "app.zip")
        self.assertTrue(os.path.isfile(app_zip))
        with zipfile.ZipFile(app_zip, "r") as zf:
            names = set(zf.namelist())
        self.assertIn("app/chat/marbles/blue0.png", names)
        self.assertIn("app/chat/marbles/silver2.png", names)

    def test_g4_verify_chat_check_runs_only_when_installed(self):
        import common
        import chat_minds
        verify_mod = common.load_script(
            "g4_verify_chat_test", os.path.join(common.ROOT, "pi", "bin", "g4-verify"))
        self.assertTrue(verify_mod.check_chat_service(
            True,
            unit_path=os.path.join(self.tmp, "missing.service"),
            nginx_path=os.path.join(self.tmp, "missing.conf"),
        ))
        self.assertFalse(verify_mod.is_chat_installed(
            unit_path=os.path.join(self.tmp, "missing.service"),
            nginx_path=os.path.join(self.tmp, "missing.conf"),
        ))

        # Frontmatter audit helper used by g4-verify catches tampering
        good_md = chat_minds.render_mind_agent_md({
            "id": "m_abcd1234", "name": "Poetry",
            "instructions": "Write haiku.", "web_search": False,
        })
        ok_good, _ = chat_minds.verify_agent_frontmatter(good_md)
        self.assertTrue(ok_good)
        tampered = good_md.replace("tools: []", "tools:\n  - run_command")
        ok_bad, reason = chat_minds.verify_agent_frontmatter(tampered)
        self.assertFalse(ok_bad)
        self.assertTrue(bool(reason))

    def test_download_release_apps_checksum_idempotent_and_warnings(self):
        """S9: setup.sh downloads images matching SHA-256, warns and continues on
        wrong/missing/pending ones, and a second run downloads nothing."""
        import hashlib

        good1 = b"FAKE_MUSIC_DMG_BYTES_V111"
        good2 = b"FAKE_CHAT_DMG_BYTES_V100"
        bad1 = b"TAMPERED_VIDEO_DMG_BYTES"
        sha_good1 = hashlib.sha256(good1).hexdigest()
        sha_good2 = hashlib.sha256(good2).hexdigest()
        sha_expected_bad = hashlib.sha256(b"EXPECTED_VIDEO_BYTES").hexdigest()

        src_dir = os.path.join(self.tmp, "rel_src_dl")
        os.makedirs(src_dir, exist_ok=True)
        with open(os.path.join(src_dir, "G4-Music-1.1.1.dmg"), "wb") as fh:
            fh.write(good1)
        with open(os.path.join(src_dir, "G4-Video-1.1.0.dmg"), "wb") as fh:
            fh.write(bad1)
        with open(os.path.join(src_dir, "G4-Chat-1.0.0.dmg"), "wb") as fh:
            fh.write(good2)

        manifest = os.path.join(self.tmp, "apps.txt")
        with open(manifest, "w", encoding="utf-8") as fh:
            fh.write(
                "# test manifest\n"
                "G4-Music-1.1.1.dmg %d %s https://example.invalid/G4-Music-1.1.1.dmg\n"
                "G4-Video-1.1.0.dmg %d %s https://example.invalid/G4-Video-1.1.0.dmg\n"
                "G4-Missing-1.0.0.dmg 10 %s https://example.invalid/G4-Missing-1.0.0.dmg\n"
                "G4-Pending-1.0.0.dmg 0 PENDING https://example.invalid/G4-Pending-1.0.0.dmg\n"
                "G4-Chat-1.0.0.dmg %d %s https://example.invalid/G4-Chat-1.0.0.dmg\n"
                % (len(good1), sha_good1, len(bad1), sha_expected_bad, sha_good1, len(good2), sha_good2)
            )

        dl_log = os.path.join(self.tmp, "curl_dl.log")
        _write_exe(
            os.path.join(self.mock_bin, "curl"),
            '#!/bin/sh\n'
            'out=""; url=""\n'
            'while [ $# -gt 0 ]; do\n'
            '  case "$1" in\n'
            '    -o) out="$2"; shift 2 ;;\n'
            '    --max-time) shift 2 ;;\n'
            '    -*) shift ;;\n'
            '    *) url="$1"; shift ;;\n'
            '  esac\n'
            'done\n'
            'base="$(basename "$url")"\n'
            'echo "$base" >> "%s"\n'
            'if [ -f "%s/$base" ]; then\n'
            '  cp "%s/$base" "$out"\n'
            '  exit 0\n'
            'fi\n'
            'exit 22\n' % (dl_log, src_dir, src_dir),
        )

        # First run: installs good1 & good2, warns on bad1, missing, and pending
        res = self._run_fn('download_release_apps "%s"' % manifest)
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        apps_dir = os.path.join(self.var_dir, "drop", "apps")
        self.assertTrue(os.path.isfile(os.path.join(apps_dir, "G4-Music-1.1.1.dmg")))
        self.assertTrue(os.path.isfile(os.path.join(apps_dir, "G4-Chat-1.0.0.dmg")))
        self.assertFalse(os.path.exists(os.path.join(apps_dir, "G4-Video-1.1.0.dmg")))
        self.assertFalse(os.path.exists(os.path.join(apps_dir, "G4-Missing-1.0.0.dmg")))
        self.assertFalse(os.path.exists(os.path.join(apps_dir, "G4-Pending-1.0.0.dmg")))
        self.assertIn("failed SHA-256 check", res.stderr)
        self.assertIn("could not download G4-Missing-1.0.0.dmg", res.stderr)
        self.assertIn("skipping G4-Pending-1.0.0.dmg", res.stderr)

        # Second run with only valid entries: downloads NOTHING
        manifest_valid = os.path.join(self.tmp, "apps_valid.txt")
        with open(manifest_valid, "w", encoding="utf-8") as fh:
            fh.write(
                "G4-Music-1.1.1.dmg %d %s https://example.invalid/G4-Music-1.1.1.dmg\n"
                "G4-Chat-1.0.0.dmg %d %s https://example.invalid/G4-Chat-1.0.0.dmg\n"
                % (len(good1), sha_good1, len(good2), sha_good2)
            )
        with open(dl_log, "w", encoding="utf-8") as fh:
            fh.write("")
        res2 = self._run_fn('download_release_apps "%s"' % manifest_valid)
        self.assertEqual(res2.returncode, 0, msg=res2.stderr + res2.stdout)
        with open(dl_log, "r", encoding="utf-8") as fh:
            self.assertEqual(fh.read().strip(), "", "second run must not re-download verified files")
        self.assertIn("already present with verified SHA-256", res2.stdout)

    def test_chat_install_with_non_agy_backend_skips_agy_and_lock_test(self):
        """S13: With backend = echo in g4chat.conf, setup.sh chat skips installing
        agy and its lock test, but still runs the live smoke test."""
        extra = self._setup_chat_mocks(user_exists=True)
        chat_conf = os.path.join(self.etc_dir, "g4chat.conf")
        with open(chat_conf, "w", encoding="utf-8") as fh:
            fh.write("[chat]\nbackend = echo\nmodel = echo\n")
        # Make agy binary absent and make runuser fail if agy install/lock test were attempted
        missing_agy = os.path.join(self.tmp, "no_such_agy")
        res = self._run_fn(
            "cmd_chat_install",
            extra_env=dict(extra, G4_CHAT_AGY_BIN=missing_agy),
        )
        self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
        self.assertIn("skipping agy install and agy lock test", res.stdout)
        self.assertIn("live g4-chat smoke test passed", res.stdout)
        calls = self._read_calls()
        self.assertNotIn("antigravity.google/install.sh", calls)
        self.assertNotIn("Security lock test", calls)
        self.assertIn("/internal/smoke", calls)
        self.assertTrue(os.path.isfile(os.path.join(self.base_dir, "lib", "chat_echo.py")))


if __name__ == "__main__":
    unittest.main()


class ConfirmPromptTests(unittest.TestCase):
    def test_prompt_drops_typeahead_and_asks_again(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "setup.sh")) as f:
            text = f.read()
        self.assertIn("while IFS= read -r -t 1 _;", text)
        self.assertIn("type yes or no", text)

    def test_update_message_instructs_rebuilding_both_apps_and_deleting_app_zip(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "setup.sh")) as f:
            text = f.read()
        self.assertIn("delete ~/Desktop/Drop/app.zip first", text)
        self.assertIn("sh g4build.sh && sh g4build.sh chat", text)

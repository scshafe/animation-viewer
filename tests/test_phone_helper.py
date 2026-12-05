"""scripts/phone-install-helper.sh against a stand-in launchctl, with a fake
scripts/phone-install.sh in the checkout, so the helper's logic runs on Linux.
Whether launchd really starts the job in the desktop session was measured by the
owner on the Mac (docs/phone-install.md)."""

import os
import plistlib
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
LABEL = "com.scshafe.animationviewer.phone-install"

LAUNCHCTL = r"""#!/bin/sh
echo "launchctl $*" >> "$STUB_LOG"
case "$1" in
  bootstrap)
    [ -z "$STUB_NOSESSION" ] || { echo "Bootstrap failed: 125: Domain does not support specified action" >&2; exit 125; }
    touch "$STUB_STATE/loaded" ;;
  bootout) rm -f "$STUB_STATE/loaded" ;;
  print)
    [ -f "$STUB_STATE/loaded" ] || exit 113
    if [ -f "$STUB_STATE/running" ]; then echo "	state = running"; else echo "	state = not running"; fi ;;
  kickstart)
    [ -z "$STUB_NOSESSION" ] || exit 113
    [ -f "$STUB_STATE/loaded" ] || exit 113
    if [ -n "$STUB_HOLD" ]; then touch "$STUB_STATE/running"; exit 0; fi
    ( touch "$STUB_STATE/running"; /bin/bash "$STUB_HELPER" job; rm -f "$STUB_STATE/running" ) >/dev/null 2>&1 &
    ;;
esac
exit 0
"""

FAKE_INSTALL = r"""#!/usr/bin/env bash
echo "ARGS: $*"
echo "request-env-leak: ${EVIL:-none}"
if [ -n "$FAKE_DETACH" ]; then git checkout -q --detach HEAD~1 2>/dev/null || git checkout -q --detach; fi
echo "RESULT: fake finished"
exit "${FAKE_EXIT:-0}"
"""


def sh(path, body):
    path.write_text(body)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)


class Helper(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.checkout = self.tmp / "check out"  # a space on purpose
        (self.checkout / "scripts").mkdir(parents=True)
        shutil.copy(REPO / "scripts/phone-install-helper.sh", self.checkout / "scripts")
        sh(self.checkout / "scripts/phone-install.sh", FAKE_INSTALL)
        git = lambda *a: subprocess.run(
            ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *a],
            cwd=self.checkout, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        git("init", "-q", "-b", "main")
        git("add", "-A")
        git("commit", "-q", "-m", "one")
        (self.checkout / "x").write_text("x")
        git("add", "-A")
        git("commit", "-q", "-m", "two")
        bindir = self.tmp / "bin"
        bindir.mkdir()
        sh(bindir / "launchctl", LAUNCHCTL)
        sh(bindir / "uname", "#!/bin/sh\necho Darwin\n")
        self.stubstate = self.tmp / "stubstate"
        self.stubstate.mkdir()
        self.log = self.tmp / "calls.log"
        self.log.write_text("")
        self.helper = self.checkout / "scripts/phone-install-helper.sh"
        self.env = dict(os.environ)
        self.env.update(
            PATH=f"{bindir}:{os.environ['PATH']}", HOME=str(self.home),
            STUB_LOG=str(self.log), STUB_STATE=str(self.stubstate),
            STUB_HELPER=str(self.helper))
        for k in ("STUB_NOSESSION", "STUB_HOLD", "FAKE_EXIT", "FAKE_DETACH"):
            self.env.pop(k, None)
        self.state = self.home / "Library/Application Support/animation-viewer-phone-install"
        self.plist = self.home / "Library/LaunchAgents" / f"{LABEL}.plist"

    def helper_run(self, *args, **extra):
        env = dict(self.env)
        env.update(extra)
        return subprocess.run(["bash", str(self.helper), *args], env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)

    def install(self):
        r = self.helper_run("install")
        self.assertEqual(r.returncode, 0, r.stdout)
        return r

    def test_install_writes_a_minimal_launch_agent(self):
        r = self.install()
        plist = plistlib.loads(self.plist.read_bytes())
        self.assertEqual(plist["Label"], LABEL)
        self.assertEqual(plist["ProgramArguments"],
                         ["/bin/bash", str(self.helper), "job"])
        self.assertIs(plist["RunAtLoad"], False)
        self.assertEqual(plist["LimitLoadToSessionType"], "Aqua")
        self.assertEqual(plist["ProcessType"], "Background")
        for forbidden in ("KeepAlive", "StartInterval", "StartCalendarInterval",
                          "WatchPaths", "QueueDirectories"):
            self.assertNotIn(forbidden, plist)
        self.assertEqual(stat.S_IMODE(self.state.stat().st_mode), 0o700)
        self.assertIn("~/Library/LaunchAgents", r.stdout)
        self.assertNotIn(str(self.home), r.stdout)

    def test_install_is_idempotent(self):
        self.install()
        self.install()
        calls = self.log.read_text()
        self.assertEqual(calls.count("launchctl bootstrap"), 2)
        self.assertEqual(calls.count("launchctl bootout"), 2)
        self.assertTrue((self.stubstate / "loaded").exists())

    def test_no_desktop_session_is_a_plain_message(self):
        r = self.helper_run("install", STUB_NOSESSION="1")
        self.assertEqual(r.returncode, 13, r.stdout)
        self.assertIn("desktop session", r.stdout)
        self.install()
        r = self.helper_run("run", STUB_NOSESSION="1")
        self.assertEqual(r.returncode, 13, r.stdout)
        self.assertFalse((self.state / "request").exists())

    def test_run_needs_the_install(self):
        r = self.helper_run("run")
        self.assertEqual(r.returncode, 11, r.stdout)

    def test_run_streams_the_report_and_passes_arguments(self):
        self.install()
        r = self.helper_run("run", "--ref", "feature/x-1", "--device", "My Phone")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("ARGS: --ref feature/x-1 --device My Phone", r.stdout)
        self.assertIn("RESULT: fake finished", r.stdout)
        self.assertFalse((self.state / "request").exists())
        self.assertEqual(stat.S_IMODE((self.state / "result").stat().st_mode), 0o600)

    def test_run_returns_the_install_scripts_exit_code(self):
        self.install()
        r = self.helper_run("run", FAKE_EXIT="7")
        self.assertEqual(r.returncode, 7, r.stdout)
        s = self.helper_run("status")
        self.assertIn("exit 7", s.stdout)
        self.assertIn("RESULT: fake finished", s.stdout)

    def test_a_ref_run_puts_the_checkout_back(self):
        self.install()
        r = self.helper_run("run", "--ref", "main", FAKE_DETACH="1")
        self.assertEqual(r.returncode, 0, r.stdout)
        head = subprocess.run(["git", "symbolic-ref", "--short", "HEAD"], cwd=self.checkout,
                              text=True, stdout=subprocess.PIPE).stdout.strip()
        self.assertEqual(head, "main")

    def test_bad_arguments_are_refused_before_anything_starts(self):
        self.install()
        for ref in ("$(touch pwned)", "a b", "-x", "a;b", "../x", "a..b", "x`id`",
                    "a" * 101, "x.lock", "a//b", "x@{u}"):
            r = self.helper_run("run", "--ref", ref)
            self.assertEqual(r.returncode, 2, (ref, r.stdout))
        for dev in ("-x", " x", "a\nb", "a\tb", "x" * 65):
            r = self.helper_run("run", "--device", dev)
            self.assertEqual(r.returncode, 2, (dev, r.stdout))
        self.assertEqual(self.helper_run("run", "--other").returncode, 2)
        self.assertNotIn("kickstart", self.log.read_text())
        self.assertFalse((self.tmp / "pwned").exists())

    def test_the_job_rechecks_a_tampered_request(self):
        self.install()
        req = self.state / "request"
        req.write_text("ref=$(touch pwned)\ndevice=\n")
        r = subprocess.run(["bash", str(self.helper), "job"], env=self.env, cwd=self.tmp,
                           text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(r.returncode, 2)
        self.assertIn("invalid ref", (self.state / "log").read_text())
        self.assertNotIn("ARGS", (self.state / "log").read_text())
        self.assertFalse(req.exists())
        req.write_text("ref=main\ncommand=rm -rf /\n")
        r = subprocess.run(["bash", str(self.helper), "job"], env=self.env, cwd=self.tmp)
        self.assertEqual(r.returncode, 2)
        self.assertNotIn("ARGS", (self.state / "log").read_text())

    def test_a_second_run_is_refused_while_one_is_going(self):
        self.install()
        r = self.helper_run("run", "--no-wait", STUB_HOLD="1")
        self.assertEqual(r.returncode, 0, r.stdout)
        r = self.helper_run("run", STUB_HOLD="1")
        self.assertEqual(r.returncode, 12, r.stdout)
        self.assertIn("running:   yes", self.helper_run("status").stdout)

    def test_a_stale_request_is_cleared(self):
        self.install()
        req = self.state / "request"
        req.write_text("ref=\ndevice=\n")
        old = req.stat().st_mtime - 600
        os.utime(req, (old, old))
        r = self.helper_run("run")
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_status_and_uninstall(self):
        r = self.helper_run("status")
        self.assertIn("installed: no", r.stdout)
        self.assertIn("none yet", r.stdout)
        self.install()
        self.assertIn("installed: yes", self.helper_run("status").stdout)
        r = self.helper_run("uninstall")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertFalse(self.plist.exists())
        self.assertFalse(self.state.exists())
        self.assertFalse((self.stubstate / "loaded").exists())

    def test_nothing_printed_names_the_account_or_home(self):
        self.install()
        out = self.helper_run("run").stdout + self.helper_run("status").stdout
        self.assertNotIn(str(self.home), out)
        self.assertNotIn(os.environ.get("USER", "\0"), out.replace("scripts", ""))

    def test_usage(self):
        self.assertEqual(self.helper_run().returncode, 2)
        self.assertEqual(self.helper_run("frobnicate").returncode, 2)


if __name__ == "__main__":
    unittest.main()

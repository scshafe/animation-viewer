"""scripts/phone-install.sh, run against stand-ins for xcodegen, xcodebuild and
xcrun, so its logic is checked on Linux. What the real tools print is checked by
the owner on the Mac (docs/phone-install.md)."""

import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TEAM = "Q7Z9K2M4XA"
DEVICE_ID = "00008110-000A1B2C3D4E5F67"
DEVICE_NAME = "Zed's Pocket"

XCODEGEN = "#!/bin/sh\necho \"xcodegen $*\" >> \"$STUB_LOG\"\nexit 0\n"

XCODEBUILD = r"""#!/bin/sh
echo "xcodebuild $*" >> "$STUB_LOG"
if [ -n "$STUB_REPLACE" ]; then printf 'echo replaced; exit 99\n' > "$STUB_REPLACE"; fi
dd=""
while [ $# -gt 0 ]; do
  if [ "$1" = -derivedDataPath ]; then dd=$2; fi
  shift
done
case "${STUB_BUILD:-ok}" in
  signing) echo "error: errSecInternalComponent"; exit 65 ;;
  metal) echo "error: cannot execute tool 'metal' due to missing Metal Toolchain; use: xcodebuild -downloadComponent MetalToolchain"; exit 65 ;;
  fail) echo "/Users/someone/src/x.swift:3:1: error: boom for team Q7Z9K2M4XA"; exit 65 ;;
esac
mkdir -p "$dd/Build/Products/Debug-iphoneos/AnimationViewer.app"
echo "** BUILD SUCCEEDED **"
"""

XCRUN = r"""#!/bin/sh
echo "xcrun $*" >> "$STUB_LOG"
if [ "$1 $2 $3" = "devicectl list devices" ]; then
  cp "$STUB_DEVICES" "$5"
  exit 0
fi
if [ "$STUB_FAIL" = "$3" ]; then echo "error: the device is locked"; exit 1; fi
echo "done for $5"
"""


def device(name, ident, phone=True, paired=True, tunnel="disconnected"):
    return {
        "identifier": ident,
        "deviceProperties": {"name": name},
        "hardwareProperties": {
            "deviceType": "iPhone" if phone else "iPad",
            "udid": ident,
        },
        "connectionProperties": {
            "pairingState": "paired" if paired else "unpaired",
            "tunnelState": tunnel,
        },
    }


def run(cmd, cwd, env=None, check=True):
    return subprocess.run(cmd, cwd=cwd, env=env, check=check, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


class PhoneInstall(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        origin = self.tmp / "origin.git"
        run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], self.tmp)
        self.work = self.tmp / "work"
        run(["git", "clone", "-q", str(origin), str(self.work)], self.tmp)
        (self.work / "scripts").mkdir()
        shutil.copy(REPO / "scripts/phone-install.sh", self.work / "scripts")
        (self.work / "project.yml").write_text("name: AnimationViewer\n")
        (self.work / ".gitignore").write_text("project.local.yml\nbuild-cache/\n")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid",
                 "commit", "-q", "-m", "first")
        self.git("push", "-q", "-u", "origin", "main")
        bindir = self.tmp / "bin"
        bindir.mkdir()
        for name, body in (("xcodegen", XCODEGEN), ("xcodebuild", XCODEBUILD),
                           ("xcrun", XCRUN)):
            f = bindir / name
            f.write_text(body)
            f.chmod(f.stat().st_mode | stat.S_IEXEC)
        self.log = self.tmp / "calls.log"
        self.log.write_text("")
        self.devices = self.tmp / "devices.json"
        self.set_devices([device(DEVICE_NAME, DEVICE_ID)])
        self.env = dict(os.environ)
        self.env.update(
            PATH=f"{bindir}:{os.environ['PATH']}",
            STUB_LOG=str(self.log),
            STUB_DEVICES=str(self.devices),
            AV_BUILD_DIR=str(self.tmp / "build-cache"),
            HOME=str(self.tmp / "home"),
        )
        self.env.pop("SSH_CONNECTION", None)
        self.env.pop("SSH_TTY", None)
        (self.tmp / "home").mkdir()

    def git(self, *args):
        return run(["git", *args], self.work).stdout

    def set_devices(self, devs):
        self.devices.write_text(json.dumps({"result": {"devices": devs}}))

    def sign(self):
        (self.work / "project.local.yml").write_text(
            f"include:\n  - project.yml\nsettings:\n  base:\n    DEVELOPMENT_TEAM: {TEAM}\n")

    def go(self, *args, **extra):
        env = dict(self.env)
        env.update(extra)
        return subprocess.run(["bash", "scripts/phone-install.sh", *args],
                              cwd=self.work, env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def calls(self):
        return self.log.read_text()

    def assertSafe(self, out):
        for secret in (TEAM, DEVICE_ID, DEVICE_NAME, str(self.tmp / "home")):
            self.assertNotIn(secret, out)

    def test_check_builds_unsigned_without_a_phone_or_local_yml(self):
        r = self.go("--check", "--jobs", "4")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", self.calls())
        self.assertNotIn("-allowProvisioningUpdates", self.calls())
        self.assertNotIn("devicectl", self.calls())
        self.assertIn("-jobs 4", self.calls())
        self.assertIn("RESULT: ok", r.stdout)

    def test_dirty_tree_is_refused_unless_no_pull(self):
        (self.work / "project.yml").write_text("name: changed\n")
        r = self.go("--check")
        self.assertEqual(r.returncode, 3, r.stdout)
        self.assertIn("uncommitted", r.stdout)
        self.assertIn("RESULT: failed at step 'source'", r.stdout)
        self.assertEqual(self.go("--check", "--no-pull").returncode, 0)

    def test_pull_fast_forwards_and_ref_checks_out_a_branch(self):
        other = self.tmp / "other"
        run(["git", "clone", "-q", str(self.tmp / "origin.git"), str(other)], self.tmp)
        (other / "new.txt").write_text("x\n")
        run(["git", "add", "-A"], other)
        run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid",
             "commit", "-q", "-m", "second"], other)
        run(["git", "push", "-q", "origin", "main"], other)
        run(["git", "checkout", "-q", "-b", "feature"], other)
        (other / "feature.txt").write_text("y\n")
        run(["git", "add", "-A"], other)
        run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid",
             "commit", "-q", "-m", "third"], other)
        run(["git", "push", "-q", "origin", "feature"], other)
        r = self.go("--check")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertTrue((self.work / "new.txt").exists())
        r = self.go("--check", "--ref", "feature")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertTrue((self.work / "feature.txt").exists())
        r = self.go("--check", "--ref", "no-such-branch")
        self.assertEqual(r.returncode, 3, r.stdout)

    def test_usage_errors(self):
        self.assertEqual(self.go("--ref", "x", "--no-pull").returncode, 2)
        self.assertEqual(self.go("--check", "--device", "x").returncode, 2)
        self.assertEqual(self.go("--jobs", "abc").returncode, 2)
        self.assertEqual(self.go("--nope").returncode, 2)

    def test_missing_local_yml_points_at_the_example(self):
        r = self.go("--no-pull")
        self.assertEqual(r.returncode, 4, r.stdout)
        self.assertIn("project.local.yml.example", r.stdout)

    def test_placeholder_team_is_refused(self):
        (self.work / "project.local.yml").write_text("    DEVELOPMENT_TEAM: ABCDE12345\n")
        self.assertEqual(self.go("--no-pull").returncode, 4)

    def test_full_run_installs_opens_and_reports_safely(self):
        self.sign()
        r = self.go("--no-pull")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("-allowProvisioningUpdates", self.calls())
        self.assertIn("device install app", self.calls())
        self.assertIn("process launch", self.calls())
        self.assertIn("com.scshafe.animationviewer", self.calls())
        self.assertIn("RESULT: ok: installed and opened", r.stdout)
        self.assertSafe(r.stdout)

    def test_device_choice(self):
        self.sign()
        self.set_devices([device(DEVICE_NAME, DEVICE_ID),
                          device("Other", "11111111-2222333344445555")])
        r = self.go("--no-pull")
        self.assertEqual(r.returncode, 8, r.stdout)
        self.assertSafe(r.stdout)
        r = self.go("--no-pull", "--device", "Other")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("--device 11111111-2222333344445555", self.calls())
        self.assertEqual(self.go("--no-pull", "--device", "Missing").returncode, 8)

    def test_no_paired_iphone(self):
        self.sign()
        self.set_devices([device("Pad", "AAAA", phone=False),
                          device("Far", "BBBB", paired=False)])
        self.assertEqual(self.go("--no-pull").returncode, 8)

    def test_paired_but_unavailable_has_its_own_code(self):
        self.sign()
        self.set_devices([device(DEVICE_NAME, DEVICE_ID, tunnel="unavailable")])
        r = self.go("--no-pull")
        self.assertEqual(r.returncode, 7, r.stdout)
        self.assertIn("Unlock", r.stdout)
        self.assertIn("Wi-Fi", r.stdout)
        self.assertNotIn("device install", self.calls())
        self.assertSafe(r.stdout)

    def test_keychain_failure_is_explained(self):
        self.sign()
        r = self.go("--no-pull", STUB_BUILD="signing")
        self.assertEqual(r.returncode, 6, r.stdout)
        self.assertIn("Terminal window", r.stdout)
        self.assertIn("RESULT: failed at step 'build' (exit 6)", r.stdout)

    def test_build_errors_are_redacted(self):
        self.sign()
        r = self.go("--no-pull", STUB_BUILD="fail")
        self.assertEqual(r.returncode, 5, r.stdout)
        self.assertIn("boom", r.stdout)
        self.assertNotIn(TEAM, r.stdout)

    def test_missing_metal_toolchain_is_explained(self):
        self.sign()
        r = self.go("--no-pull", STUB_BUILD="metal")
        self.assertEqual(r.returncode, 5, r.stdout)
        self.assertIn("Metal Toolchain", r.stdout)
        self.assertIn("xcodebuild -downloadComponent MetalToolchain", r.stdout)
        self.assertIn("RESULT: failed at step 'build' (exit 5): the build needs the Metal Toolchain", r.stdout)

    def test_install_and_launch_failures(self):
        self.sign()
        r = self.go("--no-pull", STUB_FAIL="install")
        self.assertEqual(r.returncode, 9, r.stdout)
        self.assertIn("locked", r.stdout)
        r = self.go("--no-pull", STUB_FAIL="process")
        self.assertEqual(r.returncode, 10, r.stdout)
        self.assertSafe(r.stdout)

    def test_replacing_the_script_mid_run_changes_nothing(self):
        # --ref checks out another commit while bash is still reading the file.
        r = self.go("--check", STUB_REPLACE=str(self.work / "scripts/phone-install.sh"))
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("RESULT: ok", r.stdout)
        self.assertNotIn("replaced", r.stdout)

    def test_bundle_id_matches_the_spec(self):
        script = (REPO / "scripts/phone-install.sh").read_text()
        spec = (REPO / "project.yml").read_text()
        self.assertIn("BUNDLE_ID=com.scshafe.animationviewer", script)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.scshafe.animationviewer", spec)


if __name__ == "__main__":
    unittest.main()

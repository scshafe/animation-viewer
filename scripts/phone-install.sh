#!/usr/bin/env bash
# Build, sign and install the app on the owner's iPhone from a Mac.
# Run from a checkout of this repository, in a Terminal window of the logged-in
# desktop session (docs/phone-install.md). Development stays on Linux; git
# carries the files, this script is the only thing the Mac does.
#
# Works with the bash 3.2 that macOS ships. The report at the end prints no
# device identifier or name, team id, account name or host name, so it is safe
# to paste into an issue of this public repository.
set -euo pipefail

# Exit codes (docs/phone-install.md).
EX_OK=0
EX_USAGE=2
EX_SOURCE=3     # dirty tree, git could not fetch, fast-forward or check out
EX_SETUP=4      # no XcodeGen, no usable project.local.yml
EX_BUILD=5      # the build failed
EX_SIGNING=6    # signing cannot reach the login keychain
EX_UNAVAILABLE=7 # the phone is paired but not available right now
EX_NODEVICE=8   # no paired iPhone, or --device matches none or several
EX_INSTALL=9    # the install failed
EX_LAUNCH=10    # installed, but the app could not be opened

SCHEME=AnimationViewer
PROJECT=AnimationViewer.xcodeproj
BUNDLE_ID=com.scshafe.animationviewer
EXAMPLE_TEAM=ABCDE12345

usage() {
  cat <<'EOF'
usage: scripts/phone-install.sh [--ref <git ref>] [--no-pull] [--device <name or id>]
                                [--check] [--jobs N]

  (default)         fetch and fast-forward the current branch, then build, sign,
                    install on the phone and open the app
  --ref <ref>       build any pushed branch, tag or commit instead
  --no-pull         build the tree as it is (a dirty tree is allowed)
  --device <x>      the phone to use, by name or id; default: the only paired iPhone
  --check           unsigned build only: no signing, no phone
  --jobs N          parallel build jobs (default: the build tool's choice)

Exit codes are listed in docs/phone-install.md.
EOF
}

# The whole body is in main, called on the last line: --ref checks out another
# commit while bash is still reading this file, and a function is parsed in full
# before it runs, so a replaced file cannot change what runs.
main() {
  REF=""
  PULL=1
  DEVICE=""
  CHECK=0
  JOBS=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --ref) [ $# -ge 2 ] || { usage; exit "$EX_USAGE"; }; REF=$2; shift 2 ;;
      --no-pull) PULL=0; shift ;;
      --device) [ $# -ge 2 ] || { usage; exit "$EX_USAGE"; }; DEVICE=$2; shift 2 ;;
      --check) CHECK=1; shift ;;
      --jobs) [ $# -ge 2 ] || { usage; exit "$EX_USAGE"; }; JOBS=$2; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) echo "unknown argument: $1" >&2; usage >&2; exit "$EX_USAGE" ;;
    esac
  done
  if [ -n "$REF" ] && [ "$PULL" = 0 ]; then
    echo "--ref and --no-pull contradict each other: --ref changes the tree." >&2
    exit "$EX_USAGE"
  fi
  if [ "$CHECK" = 1 ] && [ -n "$DEVICE" ]; then
    echo "--check never touches a phone; drop --device." >&2
    exit "$EX_USAGE"
  fi
  case "$JOBS" in
    ""|[1-9]|[1-9][0-9]) ;;
    *) echo "--jobs needs a number between 1 and 99." >&2; exit "$EX_USAGE" ;;
  esac

  cd "$(dirname "$0")/.."

  BUILD_DIR=${AV_BUILD_DIR:-$HOME/Library/Caches/animation-viewer-build}
  DERIVED="$BUILD_DIR/DerivedData"
  mkdir -p "$BUILD_DIR"
  TEAM=""
  SECRETS=""   # values to hide from anything printed; one per line

  # ---- reporting ---------------------------------------------------------------

  REPORT=""
  STEP=""
  STEP_T0=$SECONDS
  REASON=""
  COMMIT="unknown"
  STARTED=0
  DEVJSON=""

  add_secret() {
    [ "${#1}" -ge 3 ] || return 0
    SECRETS="$SECRETS$1"$'\n'
  }

  # Hide the home folder, account and host names, the signing team and the phone,
  # plus anything shaped like a device id or a team id.
  redact() {
    AV_HOME=$HOME AV_SECRETS="$SECRETS$(id -un)"$'\n'"$(hostname 2>/dev/null || true)"$'\n'"$(hostname -s 2>/dev/null || true)" \
      perl -pe '
        BEGIN {
          @s = grep { length($_) >= 3 } split /\n/, $ENV{AV_SECRETS};
          $h = $ENV{AV_HOME};
        }
        s/\Q$h\E/~/g if length $h > 1;
        for my $v (@s) { s/\Q$v\E/<hidden>/g }
        s/\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f-]{8,}\b/<id>/g;
        s/\b[0-9]{8}-[0-9A-F]{16}\b/<id>/g;
        s/\b(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{10}\b/<team>/g;
      '
  }

  say() { printf '%s\n' "$*" | redact; }

  step_start() {
    STEP=$1
    STEP_T0=$SECONDS
    STARTED=1
    echo "==> $1"
  }

  record() { # step status detail
    REPORT="$REPORT$(printf '  %-8s %-5s %4ss  %s' "$1" "$2" "$((SECONDS - STEP_T0))" "${3:-}")"$'\n'
  }

  step_ok() { record "$STEP" ok "${1:-}"; }

  die() { # exit-code reason [hint lines...]
    local code=$1 reason=$2
    shift 2
    REASON=$reason
    record "$STEP" FAIL "$reason"
    say "$reason"
    local line
    for line in "$@"; do say "  $line"; done
    exit "$code"
  }

  # shellcheck disable=SC2329  # runs from the EXIT trap
  finish() {
    local rc=$?
    if [ -n "$DEVJSON" ]; then rm -f "$DEVJSON"; fi
    [ "$STARTED" = 1 ] || exit "$rc"
    echo
    echo "---- report (safe to paste: no device, team, account or host names) ----"
    echo "commit: $COMMIT"
    if [ "$CHECK" = 1 ]; then echo "mode:   --check (unsigned build, no phone)"; fi
    printf '%s' "$REPORT"
    if [ "$rc" = 0 ]; then
      if [ "$CHECK" = 1 ]; then
        echo "RESULT: ok: unsigned build succeeded"
      else
        echo "RESULT: ok: installed and opened on the phone"
      fi
    else
      echo "RESULT: failed at step '$STEP' (exit $rc): ${REASON:-unexpected error}"
    fi
    exit "$rc"
  }
  trap finish EXIT

  # Keep the last lines of a log that look like errors, redacted.
  show_errors() { # logfile
    local n
    n=$(grep -c -E 'error:|fatal:' "$1" 2>/dev/null || true)
    if [ "${n:-0}" -gt 0 ]; then
      echo "  first errors (of $n):"
      grep -E 'error:|fatal:' "$1" | head -8 | redact | sed 's/^/    /'
    else
      echo "  (no 'error:' line in the log; the end of it:)"
      tail -n 6 "$1" | redact | sed 's/^/    /'
    fi
    echo "  full log: $(printf '%s' "$1" | redact)"
  }

  # ---- source ------------------------------------------------------------------

  step_start source
  COMMIT=$(git rev-parse --short=12 HEAD 2>/dev/null || echo unknown)

  if [ "$PULL" = 1 ]; then
    if [ -n "$(git status --porcelain)" ]; then
      die "$EX_SOURCE" "the working tree has uncommitted changes" \
        "Building would mix them into the install, and fetching could clash with them." \
        "Commit or stash them, or pass --no-pull to build the tree as it is."
    fi
    if [ -n "$REF" ]; then
      git fetch --quiet --tags --prune origin 2>/dev/null ||
        die "$EX_SOURCE" "git fetch failed" "Check the network and that origin is reachable."
      if git rev-parse --verify --quiet "refs/remotes/origin/$REF^{commit}" >/dev/null; then
        target="origin/$REF"
      elif git rev-parse --verify --quiet "$REF^{commit}" >/dev/null; then
        target=$REF
      else
        die "$EX_SOURCE" "ref not found after fetching: $REF" \
          "Push the branch first, or give a tag or a commit that is on origin."
      fi
      git checkout --quiet --detach "$target" ||
        die "$EX_SOURCE" "could not check out $REF"
    else
      branch=$(git symbolic-ref --quiet --short HEAD) ||
        die "$EX_SOURCE" "HEAD is detached, so there is no branch to fast-forward" \
          "Use --ref <branch or tag> to pick what to build, or --no-pull."
      git rev-parse --verify --quiet '@{upstream}' >/dev/null ||
        die "$EX_SOURCE" "branch $branch has no upstream" \
          "Use --ref <branch> or --no-pull."
      git fetch --quiet origin 2>/dev/null ||
        die "$EX_SOURCE" "git fetch failed" "Check the network and that origin is reachable."
      git merge --quiet --ff-only '@{upstream}' >/dev/null 2>&1 ||
        die "$EX_SOURCE" "cannot fast-forward $branch to its upstream" \
          "This clone has commits the remote does not, or history was rewritten." \
          "Do not build from it: use --ref <branch>, or fix the clone."
    fi
    COMMIT=$(git rev-parse --short=12 HEAD)
    step_ok "$COMMIT"
  else
    if [ -n "$(git status --porcelain)" ]; then COMMIT="$COMMIT (with uncommitted changes)"; fi
    echo "building the tree as it is"
    step_ok "--no-pull"
  fi

  # ---- project -----------------------------------------------------------------

  step_start project
  command -v xcodegen >/dev/null 2>&1 ||
    die "$EX_SETUP" "xcodegen is not installed" "Install it once: brew install xcodegen"
  command -v xcodebuild >/dev/null 2>&1 ||
    die "$EX_SETUP" "xcodebuild is not available" "Install Xcode and run it once to accept the licence."

  SPEC=project.yml
  if [ "$CHECK" = 0 ]; then
    [ -f project.local.yml ] ||
      die "$EX_SETUP" "project.local.yml is missing (it holds the signing team and is not in git)" \
        "Run: cp project.local.yml.example project.local.yml" \
        "then put your team id in it (docs/phone-install.md)."
    TEAM=$(sed -n 's/^[[:space:]]*DEVELOPMENT_TEAM:[[:space:]]*\([A-Za-z0-9]*\).*/\1/p' project.local.yml | head -1)
    if [ -z "$TEAM" ] || [ "$TEAM" = "$EXAMPLE_TEAM" ]; then
      die "$EX_SETUP" "project.local.yml has no real signing team yet" \
        "Replace the placeholder in it with your team id (see project.local.yml.example)."
    fi
    add_secret "$TEAM"
    SPEC=project.local.yml
  fi
  xcodegen generate --spec "$SPEC" --quiet >/dev/null 2>&1 ||
    die "$EX_BUILD" "xcodegen could not generate the project from $SPEC"
  step_ok "$SPEC"

  # ---- build -------------------------------------------------------------------

  step_start build
  jobs_args=()
  if [ -n "$JOBS" ]; then jobs_args=(-jobs "$JOBS"); fi
  LOG="$BUILD_DIR/build.log"
  PRODUCTS="$DERIVED/Build/Products/Debug-iphoneos"
  if [ "$CHECK" = 1 ]; then
    sign_args=(CODE_SIGNING_ALLOWED=NO)
    echo "unsigned build for iOS (log: $(printf '%s' "$LOG" | redact))"
  else
    sign_args=(-allowProvisioningUpdates)
    echo "signed build for iOS (log: $(printf '%s' "$LOG" | redact))"
    if [ -n "${SSH_CONNECTION:-}${SSH_TTY:-}" ]; then
      echo "  note: this looks like a remote shell. Signing usually fails there"
      echo "  (the login keychain is not available); use a Terminal window on the Mac."
    fi
  fi
  set +e
  xcodebuild build -project "$PROJECT" -scheme "$SCHEME" \
    -destination 'generic/platform=iOS' -configuration Debug \
    -derivedDataPath "$DERIVED" \
    ${jobs_args[@]+"${jobs_args[@]}"} "${sign_args[@]}" >"$LOG" 2>&1
  build_rc=$?
  set -e
  if grep -q -E 'errSecInternalComponent|User interaction is not allowed' "$LOG"; then
    die "$EX_SIGNING" "signing cannot use the login keychain from here" \
      "This happens in a remote shell (ssh) or with a locked keychain: codesign" \
      "reports errSecInternalComponent. Run the script in a Terminal window of the" \
      "logged-in desktop session on the Mac, unlock the Mac, and answer the keychain" \
      "prompt with \"Always Allow\" the first time."
  fi
  if [ "$build_rc" != 0 ] || ! grep -q '\*\* BUILD SUCCEEDED \*\*' "$LOG"; then
    show_errors "$LOG"
    if grep -q -i 'missing Metal Toolchain' "$LOG"; then
      die "$EX_BUILD" "the build needs the Metal Toolchain, which this Mac's Xcode does not have" \
        "The app has a .metal shader file, and compiling it needs that Xcode component." \
        "Install it once with: xcodebuild -downloadComponent MetalToolchain" \
        "(a download), or build a ref without .metal files."
    fi
    if grep -q -E 'No Account for Team|No profiles for|Communication with Apple failed|not registered' "$LOG"; then
      echo "  The log mentions provisioning. Open Xcode > Settings > Accounts, check that"
      echo "  the Apple ID is signed in, and that the phone is registered (docs/phone-install.md)."
    fi
    die "$EX_BUILD" "the build failed"
  fi
  APP="$PRODUCTS/$SCHEME.app"
  [ -d "$APP" ] || die "$EX_BUILD" "the build succeeded but the app was not where expected"
  step_ok

  if [ "$CHECK" = 1 ]; then
    exit "$EX_OK"
  fi

  # ---- device ------------------------------------------------------------------

  step_start device
  command -v python3 >/dev/null 2>&1 || die "$EX_SETUP" "python3 is not available (install the Xcode command line tools)"
  DEVJSON=$(mktemp "${TMPDIR:-/tmp}/av-devices.XXXXXX")
  xcrun devicectl list devices --json-output "$DEVJSON" >/dev/null 2>&1 ||
    die "$EX_NODEVICE" "devicectl could not list devices" "Needs Xcode 15 or later."

  choice=$(python3 -I - "$DEVJSON" "$DEVICE" <<'PY'
import json, sys

path, want = sys.argv[1], sys.argv[2]
try:
    devices = json.load(open(path)).get("result", {}).get("devices", [])
except Exception:
    print("BROKEN")
    sys.exit(0)

def prop(d, group, key):
    v = d.get(group, {}).get(key)
    return v if isinstance(v, str) else ""

def is_phone(d):
    hw = d.get("hardwareProperties", {})
    kind = " ".join(str(hw.get(k, "")) for k in ("deviceType", "marketingName", "productType"))
    return "iphone" in kind.lower()

def paired(d):
    return prop(d, "connectionProperties", "pairingState") == "paired"

def ids(d):
    return {prop(d, "deviceProperties", "name"), d.get("identifier", ""),
            prop(d, "hardwareProperties", "udid")} - {""}

if want:
    found = [d for d in devices if want in ids(d)]
else:
    found = [d for d in devices if is_phone(d) and paired(d)]

if not found:
    print("NOTFOUND" if want else "NONE")
elif len(found) > 1:
    print("SEVERAL", len(found))
else:
    d = found[0]
    if not paired(d):
        print("UNPAIRED")
    elif prop(d, "connectionProperties", "tunnelState") == "unavailable":
        print("UNAVAILABLE")
    else:
        print("OK", d.get("identifier", ""), prop(d, "deviceProperties", "name"), sep="\t")
PY
  )
  status=${choice%%$'\t'*}
  case "$status" in
    OK)
      rest=${choice#*$'\t'}
      DEVICE_ID=${rest%%$'\t'*}
      DEVICE_NAME=${rest#*$'\t'}
      add_secret "$DEVICE_ID"
      add_secret "$DEVICE_NAME"
      step_ok "phone found"
      ;;
    UNAVAILABLE)
      die "$EX_UNAVAILABLE" "the phone is paired but not available right now" \
        "Unlock it and keep it awake, and put it on the same Wi-Fi as the Mac" \
        "or plug in a cable. Then run the script again." \
        "(Phone Settings > Privacy & Security > Developer Mode must be on.)"
      ;;
    UNPAIRED)
      die "$EX_NODEVICE" "the phone is not paired with this Mac" \
        "Connect it with a cable, unlock it and tap Trust (docs/phone-install.md)."
      ;;
    NOTFOUND)
      die "$EX_NODEVICE" "no device matches --device" \
        "List them with: xcrun devicectl list devices"
      ;;
    SEVERAL*)
      die "$EX_NODEVICE" "more than one device matches (${status#SEVERAL })" \
        "Pass --device <name or id>; list them with: xcrun devicectl list devices"
      ;;
    BROKEN)
      die "$EX_NODEVICE" "could not read the device list"
      ;;
    *)
      die "$EX_NODEVICE" "no paired iPhone found" \
        "Pair the phone with a cable once and tap Trust, turn on Developer Mode" \
        "(Settings > Privacy & Security), then try again (docs/phone-install.md)."
      ;;
  esac

  # ---- install -----------------------------------------------------------------

  step_start install
  ILOG="$BUILD_DIR/install.log"
  if ! xcrun devicectl device install app --device "$DEVICE_ID" "$APP" >"$ILOG" 2>&1; then
    show_errors "$ILOG"
    if grep -q -i -E 'locked' "$ILOG"; then
      echo "  The phone is locked: unlock it and run the script again."
    fi
    if grep -q -i -E 'Developer Mode' "$ILOG"; then
      echo "  Turn on Developer Mode on the phone (Settings > Privacy & Security) and restart it."
    fi
    die "$EX_INSTALL" "the install failed"
  fi
  step_ok

  # ---- launch ------------------------------------------------------------------

  step_start open
  LLOG="$BUILD_DIR/launch.log"
  if ! xcrun devicectl device process launch --device "$DEVICE_ID" --terminate-existing \
    "$BUNDLE_ID" >"$LLOG" 2>&1; then
    show_errors "$LLOG"
    if grep -q -i -E 'locked' "$LLOG"; then
      echo "  The phone is locked: unlock it and open the app by hand, or run the script again."
    fi
    if grep -q -i -E 'trust|not been explicitly|invalid code signature' "$LLOG"; then
      echo "  First install: on the phone, Settings > General > VPN & Device Management,"
      echo "  trust the developer profile, then open the app."
    fi
    die "$EX_LAUNCH" "installed, but the app could not be opened"
  fi
  step_ok
  exit "$EX_OK"
}

main "$@"   # always exits

# Getting the app onto the phone

Development happens on Linux; the Mac only builds, signs and installs. Git
carries the files between the two, so no shared folder is needed. On the Mac,
one command takes a commit and puts the app on the phone:

```sh
scripts/phone-install.sh
```

## First time only

1. **Tools.** Xcode 26 (open it once and accept the licence), then
   `brew install xcodegen`. Clone this repository on the Mac.
2. **Apple ID.** Xcode > Settings > Accounts: sign in with the Apple ID that
   owns the developer team.
3. **Signing team.** `cp project.local.yml.example project.local.yml` and put
   your team id in it. The file is git-ignored; the team id never goes into git.
4. **The phone.**
   - Settings > Privacy & Security > Developer Mode: on (the phone restarts).
   - Plug it into the Mac with a cable, unlock it and tap **Trust**. After
     that, the Mac also finds it over Wi-Fi when both are on the same network.
5. **The first run, in a Terminal window on the Mac** (not over ssh): the first
   signing asks for the login keychain. Answer **Always Allow** so later runs
   are silent.
6. **On the phone, after the first install:** Settings > General > VPN & Device
   Management, trust the developer profile, then open the app.

## The command

```sh
scripts/phone-install.sh [--ref <git ref>] [--no-pull] [--device <name or id>] [--check] [--jobs N]
```

| Option | What it does |
| --- | --- |
| *(none)* | Fetches and fast-forwards the current branch, then builds, signs, installs and opens the app. Refuses a tree with uncommitted changes. |
| `--ref <ref>` | Builds any pushed branch, tag or commit (this is how unmerged work gets onto the phone). Leaves the clone on that commit, detached; run `--ref main` to come back. |
| `--no-pull` | Builds the tree as it is, uncommitted changes included. |
| `--device <x>` | The phone to use, by name or id. Default: the only paired iPhone. |
| `--check` | An unsigned build only: no signing, no phone, no `project.local.yml` needed. CI's macOS job runs it. |
| `--jobs N` | Parallel build jobs. |

The build goes to a folder under `~/Library/Caches/animation-viewer-build`
(set `AV_BUILD_DIR` to move it), outside the repository. It keeps the build,
install and launch logs there.

It ends with a report: the commit, each step's result and seconds, and one
`RESULT:` line. The report names no device, team, account or host, so it can be
pasted into an issue. Errors it shows from the build are filtered the same way;
the full log stays on the Mac.

## Exit codes

| Code | Meaning | What to do |
| --- | --- | --- |
| 0 | Done (with `--check`: the unsigned build works). | |
| 2 | Wrong options. | Read the usage text. |
| 3 | Source: uncommitted changes, fetch or fast-forward failed, ref not found. | Commit or stash, or `--no-pull`; push the branch first for `--ref`. |
| 4 | Setup: no `xcodegen`, or `project.local.yml` missing or still the placeholder. | Follow "First time only". |
| 5 | The build failed. | The report shows the first errors. If it says the Metal Toolchain is missing, the app has a `.metal` file and this Mac's Xcode lacks that component: `xcodebuild -downloadComponent MetalToolchain`, or build a ref without `.metal` files. |
| 6 | Signing cannot reach the login keychain (`errSecInternalComponent`). | Run it in a Terminal window of the logged-in desktop session, with the Mac unlocked. It always fails in an ssh shell. |
| 7 | The phone is paired but not available now. | Unlock it and keep it awake; same Wi-Fi as the Mac, or a cable. |
| 8 | No paired iPhone, or `--device` matches none or several. | Pair it by cable once; use `--device`. `xcrun devicectl list devices` lists them. |
| 9 | The install failed. | Usually a locked phone or Developer Mode off. |
| 10 | Installed, but the app would not open. | Unlock the phone; trust the developer profile (step 6). |

## Starting it from another machine

Signing works only in the logged-in desktop session of the Mac. Over a remote
shell the same build stops with `errSecInternalComponent` (exit 6). The helper
gets round that without a second signing setup: it asks the desktop session to
run the same script.

```sh
scripts/phone-install-helper.sh install      # once, from the checkout it will serve
scripts/phone-install-helper.sh run          # from a remote shell (or anywhere on the Mac)
scripts/phone-install-helper.sh run --ref some-branch --device "My Phone"
scripts/phone-install-helper.sh status
scripts/phone-install-helper.sh uninstall
```

`run` starts the job, streams what `phone-install.sh` prints, ends with its
report, and **exits with its exit code** (the table above). `--no-wait` starts
it and returns at once; `status` shows the last result. The phone is not needed
for `install`.

**What `install` adds to the Mac:** one LaunchAgent,
`~/Library/LaunchAgents/com.scshafe.animationviewer.phone-install.plist`, which
macOS lists as a new background item (System Settings > General > Login
Items), and a state folder
`~/Library/Application Support/animation-viewer-phone-install` (mode 0700) with
the request, log and last result. The agent has no `KeepAlive`, no `RunAtLoad`
and no timer: nothing runs between requests.

**What it allows:** anyone who can already open a shell as the Mac's user can
build, sign and install this app from a pushed ref, and nothing more. A request
carries only a git ref and optionally a device name. The job validates both
(a ref is letters, digits and `. _ / -`, starting with a letter or digit; no
`..`), never evaluates them, and passes them as separate arguments to this
checkout's `scripts/phone-install.sh`. The job runs that one script from the
checkout the helper was installed from; no other command, flag or path can be
passed. The agent file points at this checkout's script, so anyone who can
change that checkout can change what runs. Keep it a plain clone of this
repository. After a run with `--ref` the job puts the checkout back on the
branch it was on.

**Needs:** the Mac awake and the user logged in at the desktop (a locked screen
is fine). If nobody is logged in, `install` and `run` stop with exit 13 and say
so. The job's own `PATH` is set by the helper (Homebrew's `bin` for XcodeGen).

Exit codes of the helper itself (anything else is `phone-install.sh`'s):

| Code | Meaning |
| --- | --- |
| 2 | Wrong options, or a ref or device name that was refused. |
| 11 | Not installed (or not loaded): run `install`. |
| 12 | A run is already going. |
| 13 | Cannot reach the desktop session: log in at the Mac, keep it awake. |
| 14 | The job ended without a result, or `run` gave up watching after an hour. |

**Remove it:** `scripts/phone-install-helper.sh uninstall` boots the job out and
deletes the file and the state folder.

Both scripts have their whole body in a function called on the last line, so
`--ref` can check out another commit while they run without bash reading a
changed file.

## What was and was not checked

The script's logic (options, source handling, device choice, exit codes,
redaction) is tested on Linux against stand-ins for `xcodegen`, `xcodebuild`
and `xcrun` (`tests/test_phone_install.py`, and `tests/test_phone_helper.py` for the helper, against a stand-in `launchctl`). CI's macOS job runs `--check` for
real. The signed build, the install and the launch have only run on the
owner's Mac and phone; the device-list fields it reads come from `xcrun
devicectl list devices --json-output` as Xcode 26 writes them.

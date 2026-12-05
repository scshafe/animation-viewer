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
| 5 | The build failed. | The report shows the first errors. |
| 6 | Signing cannot reach the login keychain (`errSecInternalComponent`). | Run it in a Terminal window of the logged-in desktop session, with the Mac unlocked. It always fails in an ssh shell. |
| 7 | The phone is paired but not available now. | Unlock it and keep it awake; same Wi-Fi as the Mac, or a cable. |
| 8 | No paired iPhone, or `--device` matches none or several. | Pair it by cable once; use `--device`. `xcrun devicectl list devices` lists them. |
| 9 | The install failed. | Usually a locked phone or Developer Mode off. |
| 10 | Installed, but the app would not open. | Unlock the phone; trust the developer profile (step 6). |

## What was and was not checked

The script's logic (options, source handling, device choice, exit codes,
redaction) is tested on Linux against stand-ins for `xcodegen`, `xcodebuild`
and `xcrun` (`tests/test_phone_install.py`). CI's macOS job runs `--check` for
real. The signed build, the install and the launch have only run on the
owner's Mac and phone; the device-list fields it reads come from `xcrun
devicectl list devices --json-output` as Xcode 26 writes them.

# animation-viewer

An iPhone app for looking at a private animation library: the catalogue
sheets that show what the library holds and the short clips rendered from it.
View only. SwiftUI, iOS 26, iPhone.

The app reads a read-only feed served on a private network (a tailnet). The
library, its feed and its media are not part of this repository: everything
here is developed and tested against placeholder media made by a script.

- Brief: [docs/brief.md](docs/brief.md). Design: [docs/design.md](docs/design.md)
  (accepted). The feed contract's tooling is in `feedtools/`; the owner's
  steps to publish a feed are in [docs/feed-setup.md](docs/feed-setup.md).
- Released under the [MIT licence](LICENSE).

## Build (on a Mac)

The Xcode project is generated from `project.yml` by
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (2.46.0, pinned in
`.github/workflows/ci.yml`); the `.xcodeproj` is not committed.

```sh
swift test --package-path AnimationViewerKit     # the app's logic, unit tested
cp project.local.yml.example project.local.yml   # once: your signing team
xcodegen generate --spec project.local.yml
open AnimationViewer.xcodeproj
```

## Install on the phone (from a Mac)

```sh
scripts/phone-install.sh          # fetch, build, sign, install, open
scripts/phone-install.sh --check  # unsigned build only
```

Over ssh or from another machine: `scripts/phone-install-helper.sh run`. First-time steps, options and exit codes: [docs/phone-install.md](docs/phone-install.md).

## Try it with the placeholder feed (no library needed)

```sh
python3 feedtools/make_placeholder_feed.py /tmp/placeholder-feed   # needs ffmpeg
python3 -m http.server -d /tmp/placeholder-feed 8080
```

Then, in the simulator, Settings > Feed address: `http://localhost:8080/`.
(`http://localhost` is the only plain-http exception the app carries; the real
feed is https.) Variants for the error states: `--variant bad-json`,
`future-version`, `missing-file`, `slow-start`. To publish the real feed see
[docs/feed-setup.md](docs/feed-setup.md).

## Verify (any machine)

```sh
./scripts/verify      # Swift-free checks: scripts, project.yml, layout
```

It runs on Linux: shell syntax, then the repository's Python tests, which
check that the XcodeGen spec parses and points at files that exist, and that
generated or private files are not committed. CI runs it on every push,
plus a macOS job that runs `swift test` and builds the app for a simulator.

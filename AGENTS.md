# animation-viewer agent notes

## Start here

- An iPhone app for viewing the owner's private animation library: catalogue
  sheets (stills) and shots (clips). `docs/brief.md` is fixed: read it first.
- The app is a 3D model viewer with finished shots as video:
  `docs/design.md` (feed, cache, player) and `docs/design-3d.md` (models) are
  accepted and built. Design changes are a proposal PR with an "Owner
  decisions" section, not merged until the owner accepts.
- View only in v1: the app never writes anything back to the library.
- The app reads a read-only feed on the owner's tailnet that the owner
  session publishes. It is not live yet. The design states what the feed
  must expose and asks for it; do not assume a shape it does not have.

## Rules

- Public repository, MIT. The library is private: no clip, still, character
  art, sheet or file listing from it goes into git, an issue, a PR or a CI
  log. Tests, previews and screenshots use placeholder media made by a
  script here.
- No hostnames, addresses, account names or the tailnet's name: write
  `<tailnet>`. No tokens, keys or signing material in git.
- You cannot reach the tailnet, so you cannot fetch the real feed. Develop
  against a placeholder feed of the same shape; the owner session checks the
  real one.
- SwiftUI on `scshafe-ios`, iOS 26. `project.yml` (XcodeGen) generates the
  Xcode project; it is not committed. App logic goes in `AnimationViewerKit`
  (a Swift package with `swift test` tests); keep the app target thin.
- There is no Swift on the PC: `./scripts/verify` is Swift-free (scripts, the
  XcodeGen spec, the layout). CI's macOS job runs `swift test` and the
  simulator build; the owner runs the app from his Mac. Say in each PR what
  needs his check on the phone.
- To get a build onto the phone, the owner runs `scripts/phone-install.sh` in
  a Terminal window on his Mac (`docs/phone-install.md`);
  `scripts/phone-install-helper.sh` starts it from a remote shell. Keep both
  working when the build, `project.yml` or the signing setup change.
- CI runs: wait for it to be green before merging.
- Publishing or changing the feed, tailnet changes, the Apple developer
  account and getting a build onto the phone are the owner session's work:
  put what you need in the PR and ask.

<!-- scshafe-dev:begin landing -->
## Verify and landing

Managed by scshafe-dev: `dev adopt` and `dev update` refresh this section from `dev.toml`; change `dev.toml`, not these lines.

Before finishing, both of these must pass:

```sh
./scripts/verify
dev check .
```

How a change lands:

1. Work on a branch and open a PR.
2. Run the two commands above. If the repository is private, GitHub Actions does not run for it: verify locally and say in the PR what you ran. If it is public, wait for CI to be green.
3. Merge your own PR with a merge commit, one change at a time: `gh pr merge <N> --merge --subject "Merge #<N>: <title>"`. Never squash or rebase (both are off on the repository), and pass `--subject`: `gh pr merge` does not make the `Merge #N: <title>` subject by itself.

The project's agent may merge its own PR and push `main`; there is no approval gate.
<!-- scshafe-dev:end landing -->

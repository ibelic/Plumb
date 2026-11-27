# Plumb — working notes for Claude Code

Plumb is a macOS git client in ARM64 assembly; README.md explains the app,
the build and how each `.s` file fits in. Test changes with `make test` and
the `--snapshot` modes (README, "Good to know").

## Versions and releases

Claude manages versions and releases; the user commits and pushes.

- **When the user asks for commit text**, they are about to commit and push
  to `main`. Before giving the text, decide whether the change is a release:
  - app changes → bump the version: minor (0.x.0) for new features, patch
    (0.x.y) for fixes;
  - docs, CI or comment-only changes → keep the version (no release).
- **Bumping**: set `CFBundleShortVersionString` and `CFBundleVersion` in
  `bundle/Info.plist` (kept equal) and add `## x.y.z — YYYY-MM-DD` at the top
  of `CHANGELOG.md` with short user-facing bullets (that section becomes the
  release notes). Then give the commit text and say a release will follow.
- **On push**, `.github/workflows/release.yml` builds and tests on an Apple
  Silicon runner and, when the version has no release yet, runs `make dist`
  and publishes `vX.Y.Z` with `Plumb-X.Y.Z.dmg` / `.zip`. Check it with
  `gh run list --repo ibelic/Plumb` and `gh release list --repo ibelic/Plumb`.
- Builds are ad-hoc signed, not notarized (no Developer ID); they target
  macOS 13+ (`LSMinimumSystemVersion`, also passed to clang by the Makefile).
- Installed copies update themselves (update.s) from the latest release:
  keep the assets named `Plumb-X.Y.Z.zip` and `Plumb-X.Y.Z.zip.sha256`, the
  tag `vX.Y.Z`, the bundle id `local.plumb` and `PlumbUpdateURL` in
  Info.plist, or installed copies stop updating. Test the updater with
  `--update-test` (README, "Good to know") before changing it.
- Built files (`plumb`, `Plumb.app`, `dist/`) are in `.gitignore`, not in git.

## Testing remote folders

Remote tabs (`ssh://host/path`) are tested against a private sshd on this Mac,
never the user's servers: a throwaway host key and client key in a scratch
folder, `/usr/sbin/sshd -f CONFIG` with `Port 2222`, `ListenAddress
127.0.0.1`, `AuthorizedKeysFile` pointing at the client key, `UsePAM no`; an
ssh config with `Host plumbtest` for it; and an `ssh` wrapper first in PATH
that runs `/usr/bin/ssh -F that-config "$@"`. Then the self-test flags work on
`ssh://plumbtest/abs/path` roots (`--resolve-remote plumbtest:PATH` for Open
Remote's lookup). Each Plumb process shares one ssh connection per host
through `/tmp/plumb-<pid>-<hash>` and closes its own at exit (atexit, so the
self-tests too); a killed run's goes after a minute, or with `ssh -o
ControlPath=/tmp/plumb-<pid>-<hash> -O exit plumbtest`. Leave other
`/tmp/plumb-*` sockets alone (the user's running Plumb). Stop that sshd
afterwards.

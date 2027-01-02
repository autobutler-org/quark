---
name: release
description: Cut and monitor a Quark release using `gh release create` rather than pushing a git tag by hand. Use when asked to ship, tag, cut, draft notes for, monitor, or yank a Quark release.
---

# Quark release

Quark releases are cut with `gh release create`, not `git tag && git push`. Creating the
GitHub Release on `--target main` creates the `vX.Y.Z` tag on GitHub automatically, which
triggers [`.github/workflows/release.yml`](../../../.github/workflows/release.yml), while
keeping curated release notes in place before the mobile store jobs read them.

## Before you start

1. Fetch the latest tags and inspect what is on `origin/main` since the previous release:

   ```bash
   git fetch --tags origin
   LATEST="$(git tag -l 'v*' --sort=-v:refname | head -n 1)"
   echo "Latest tag: ${LATEST}"
   git log --format='%h %s' "${LATEST}..origin/main"
   ```

2. Check that `main` is green before cutting a release:

   ```bash
   gh run list --repo autobutler-org/quark --branch main --limit 5
   ```

3. Choose the next version in `vX.Y.Z` format (`release.yml` rejects anything that does not
   match `^v[0-9]+\.[0-9]+\.[0-9]+$` and does not auto-increment versions):
   - **Patch (`v0.X.Y+1`)** by default — for bug fixes, security fixes, and incremental UI/UX
     features that work against the existing backend API and schema.
   - **Minor (`v0.X+1.0`)** when a release introduces new or changed backend API endpoints or
     wire contracts, database migrations or on-disk format changes, or a major new capability
     or surface.
   - Confirm the target version with the maintainer before creating the release unless they
     already named it explicitly.

## Draft and preview the release notes

Write concise, plain-language user-facing notes (grouped by area with bold headings, no
internal code identifiers, no vendor names, and no AI attribution) into a temporary file,
for example `/tmp/quark-release-notes.md`.

Both `release-android.yml` and `release-ios.yml` run
[`scripts/store-release-notes.bash`](../../../scripts/store-release-notes.bash) right after
GoReleaser finishes. That script extracts everything **above** `## What's Changed` as plain
text for Google Play (500 characters) and TestFlight (4000 characters). Preview both before
publishing:

```bash
./scripts/store-release-notes.bash --tag v0.X.Y --max-chars 500 --body-file /tmp/quark-release-notes.md
./scripts/store-release-notes.bash --tag v0.X.Y --max-chars 4000 --body-file /tmp/quark-release-notes.md
```

## Create the release

```bash
gh release create v0.X.Y \
  --repo autobutler-org/quark \
  --target main \
  --title v0.X.Y \
  --notes "$(cat /tmp/quark-release-notes.md)" \
  --generate-notes \
  --fail-on-no-commits
```

How this interacts with CI:

- `gh release create` creates the `v0.X.Y` tag at `main` on GitHub and fires the tag `push`
  event that starts `.github/workflows/release.yml`.
- `--notes ... --generate-notes` puts your curated notes above GitHub's auto-generated
  `## What's Changed` section.
- [`.goreleaser.yaml`](../../../.goreleaser.yaml) sets `release.mode: keep-existing`, so
  GoReleaser attaches the server tarballs and checksums and publishes to DigitalOcean Spaces
  and Azure Blob Storage without overwriting your release notes.
- Do **not** pass `--draft`: draft releases do not create a git tag until published, so
  `release.yml` will not start.
- Note that `releases/latest` points to the new release immediately while GoReleaser takes a
  couple of minutes to build and attach assets.
- Run `git fetch --tags origin` if your local clone needs the new tag afterward.

## Monitor the release workflow

Confirm `release.yml` started on the new tag and watch its jobs:

```bash
gh run list --repo autobutler-org/quark --workflow=release.yml --limit 5
gh run view <run-id> --repo autobutler-org/quark
```

Expected pipeline order:

1. `web` — validates `vX.Y.Z` format and builds the embedded Flutter web bundle.
2. `release` — runs GoReleaser (`dist/*` tarballs and checksums to GitHub Releases,
   DigitalOcean Spaces, and Azure Blob Storage).
3. Downstream fan-out (all `needs: release`): `nix-package` (`quark-nix.tar.gz` and
   `nix-release` branch), `nixos-kernel`, `nixos-build`, `nixos-build-desktop`,
   `nixos-ota-publish`, `release-docker`, `release-ios`, `release-macos`, `release-windows`,
   `release-android`, and `release-linux`.

## Yanking a bad release

If a release ships with a critical issue, follow [`docs/release.md`](../../../docs/release.md):

```bash
make release/yank VERSION=v0.X.Y
```

That removes the artifacts from DigitalOcean Spaces and Azure Blob Storage and marks the
GitHub Release as a pre-release. Yanking does not revert the `nix-release` branch — see
`docs/release.md` to republish the prior version there if needed.

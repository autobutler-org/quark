# Release Process

## Overview

Quark releases are distributed via three sources during migration:

- **DigitalOcean Spaces CDN** — primary source for device updates
  (`quark.releases.autobutler.org/quark/<version>/`, bucket `autobutler-quark-releases`)
- **Azure Blob Storage** — dual-publish bridge mirror during migration
  (`quarkrelease.blob.core.windows.net/releases/quark/<version>/`)
- **GitHub Releases** — secondary source; also used for manual downloads

Releases are built and published by the `.goreleaser.yaml` CI pipeline when a `vX.Y.Z` tag is created.

## Releasing

Create the GitHub Release with `gh release create` targeting `main`:

```bash
gh release create v0.X.Y \
  --repo autobutler-org/quark \
  --target main \
  --title v0.X.Y \
  --notes "$(cat /tmp/release-notes.md)" \
  --generate-notes \
  --fail-on-no-commits
```

`gh release create` creates the `v0.X.Y` tag on GitHub automatically, which triggers
[`.github/workflows/release.yml`](../.github/workflows/release.yml). Putting user-facing
notes above `## What's Changed` up front ensures `release-android.yml` and `release-ios.yml`
pick them up via [`scripts/store-release-notes.bash`](../scripts/store-release-notes.bash),
and `release.mode: keep-existing` in [`.goreleaser.yaml`](../.goreleaser.yaml) keeps
GoReleaser from overwriting them while it uploads binaries, checksums, and mirror artifacts
to DigitalOcean Spaces, Azure, and GitHub. (Do not pass `--draft`, which skips tag creation
until the release is published; pushing a `v0.X.Y` tag directly also triggers the workflow.)

Preview the plain-text store notes before creating the release:

```bash
./scripts/store-release-notes.bash --tag v0.X.Y --max-chars 500 --body-file /tmp/release-notes.md
./scripts/store-release-notes.bash --tag v0.X.Y --max-chars 4000 --body-file /tmp/release-notes.md
```

The `nix-package` job then attaches `quark-nix.tar.gz`, a small flake that installs that release with Nix
([`nix/release/flake.nix`](../nix/release/flake.nix)) and carries the `services.quark` NixOS module
([nixos-service.md](nixos-service.md)). It is built after the release because it holds the hashes of the
release tarballs. To write it for a version by hand, run `./scripts/package-nix-release.bash X.Y.Z quark-nix.tar.gz`.
The job also commits the flake to the `nix-release` branch, which NixOS machines follow to update on their own.
Yanking a release does not move that branch back: publish the version before it with
`./scripts/publish-nix-branch.bash X.Y.Z quark-nix.tar.gz`.

## Yanking a release

Use this when a release ships with a critical bug and must be pulled immediately.

### DigitalOcean Spaces and Azure (takes it off the update list)

Delete the version directory from both DigitalOcean Spaces and the Azure bridge mirror.
The version listing is object-presence-driven — once removed, devices stop seeing it.

```bash
make release/yank VERSION=v0.X.Y
```

Or manually via AWS CLI (DigitalOcean Spaces) and Azure CLI:

```bash
AWS_ACCESS_KEY_ID="${SPACES_ACCESS_KEY_ID:-$AWS_ACCESS_KEY_ID}" \
AWS_SECRET_ACCESS_KEY="${SPACES_SECRET_ACCESS_KEY:-$AWS_SECRET_ACCESS_KEY}" \
AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
aws s3 rm "s3://autobutler-quark-releases/quark/v0.X.Y/" \
  --endpoint-url https://nyc3.digitaloceanspaces.com \
  --region nyc3 \
  --recursive

az storage blob delete-batch \
  --account-name quarkrelease \
  --source releases \
  --pattern "quark/v0.X.Y/*"
```

Or via the Azure Portal for the mirror: Storage account → `quarkrelease` → Containers →
`releases` → `quark/` → delete the version folder.

### GitHub Releases

Mark the release as a pre-release so `GET /repos/.../releases/latest` skips it:

```bash
gh release edit v0.X.Y --prerelease --repo autobutler-org/quark
```

Or delete it entirely if the assets should not be downloadable at all:

```bash
gh release delete v0.X.Y --repo autobutler-org/quark
```

### After yanking

1. Ship a patch release (`v0.X.Y+1`) with the fix ASAP
2. Devices that already installed the bad version need the patch — a Quark does not
   update itself (#2792), so an admin installs it from Settings > Updates

## Object path convention

```text
quark/<version>/<artifact>
```

Hosted at `https://quark.releases.autobutler.org/quark/<version>/<artifact>` (DigitalOcean
Spaces bucket `autobutler-quark-releases`) and mirrored at
`https://quarkrelease.blob.core.windows.net/releases/quark/<version>/<artifact>` during
migration.

Example:

```text
quark/v0.15.0/quark_linux_arm64.tar.gz
```

The artifact name is constructed from `ConstructArchiveName()` in
`pkg/util/updateutil/updateutil.go`.

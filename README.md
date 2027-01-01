# Quark

Your own private cloud, running in your house. Photos, files, documents — all on hardware you own, off servers you don't trust.

[![Build](https://github.com/autobutler-org/quark/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/autobutler-org/quark/actions/workflows/build.yml)
[![Code Quality](https://github.com/autobutler-org/quark/actions/workflows/check.yml/badge.svg)](https://github.com/autobutler-org/quark/actions/workflows/check.yml)
[![CodeQL](https://github.com/autobutler-org/quark/actions/workflows/codeql.yml/badge.svg?branch=main)](https://github.com/autobutler-org/quark/actions/workflows/codeql.yml)
[![Test](https://github.com/autobutler-org/quark/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/autobutler-org/quark/actions/workflows/test.yml)
[![License: MIT-0](https://img.shields.io/badge/License-MIT--0-yellow.svg)](LICENSE)

---

## What is it?

Quark is a self-hosted personal cloud that runs on a device in your home. Think Google Drive or iCloud, except the data never leaves your house and nobody's training AI on your family photos.

You buy the hardware once. No subscriptions. No data mining. It's yours.

It includes files, photos, videos, music, books, calendar, household chat (end-to-end encrypted), documents/sheets/slides, RSS/Atom feeds, and a per-account end-to-end encrypted password vault (with opt-in biometric unlock and native mobile password autofill — see [Native Password Autofill](docs/architecture/native-autofill.md) for architecture and current iOS/Android setup status).

## Stack

- **Go** + Gin — backend server
- **Flutter** — cross-platform frontend (web, iOS, Android)
- **PostgreSQL** — database
- **OpenTelemetry** — observability

## Android (Obtainium, F-Droid & direct APK)

Quark's Android app ships with zero Firebase or Google Play Services dependencies and can be installed and auto-updated without Google Play.

### Obtainium (recommended)

[Obtainium](https://obtainium.imranr.dev/) tracks GitHub Releases directly and notifies you when a new version is out.

**[Add to Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/%7B%22id%22%3A%22org.autobutler.quark%22%2C%22url%22%3A%22https%3A%2F%2Fgithub.com%2Fautobutler-org%2Fquark%22%2C%22author%22%3A%22AutoButler%22%2C%22name%22%3A%22Quark%22%2C%22additionalSettings%22%3A%22%7B%5C%22apkFilterRegEx%5C%22%3A%5C%22quark-v.*-universal%5C%5C%5C%5C.apk%24%5C%22%7D%22%7D)** — tap on Android with Obtainium installed to pre-fill the repository URL and APK filter automatically, or add it manually:

1. Tap **Add App** in Obtainium.
2. Set **App Source URL** to `https://github.com/autobutler-org/quark`.
3. Under **Filter APKs by Regular Expression**, set:
   ```regex
   quark-v.*-universal\.apk$
   ```
4. Tap **Add** and install.

Each GitHub Release attaches the universal APK generated and signed by Google Play App Signing, so Obtainium and Google Play installs share a single signing lineage and can upgrade across channels without reinstalling.

### Self-hosted F-Droid repository

If you use [F-Droid](https://f-droid.org/), Droid-ify, or Neo Store, add Quark's self-hosted F-Droid repository:

- **Repository URL:** `https://quark.releases.autobutler.org/fdroid/repo`
- **Deep link (with repository signing fingerprint):** `fdroidrepos://quark.releases.autobutler.org/fdroid/repo?fingerprint=<REPO_CERT_SHA256>`

In your F-Droid client, open **Settings → Repositories → +**, paste the repository URL (including `?fingerprint=...` when verifying the pinned repository key), and refresh. Unlike official F-Droid's source-built third signing lineage, this repository serves Quark's Google Play-signed universal APK so installs can cross-upgrade cleanly with Obtainium and Google Play.

### Direct APK download & verification

For a permanent direct link to the latest release (for direct downloads or QR codes), download [`quark-android-universal.apk`](https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk) (`https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk`) and [`quark-android-universal.apk.sha256`](https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk.sha256).

To download a specific version, grab `quark-v<version>-universal.apk` and `quark-v<version>-universal.apk.sha256` from [GitHub Releases](https://github.com/autobutler-org/quark/releases), then verify the checksum:

```bash
sha256sum -c quark-v<version>-universal.apk.sha256
# macOS:
shasum -a 256 -c quark-v<version>-universal.apk.sha256
```

The release's `SHA256SUMS` file lists both `quark-v<version>-universal.apk` and `quark-android-universal.apk`, for tools that look for that name. It covers the Android APK assets only.

You can also verify the APK's signing certificate (`apksigner verify --print-certs quark-v<version>-universal.apk` or `keytool -printcert -jarfile quark-v<version>-universal.apk`) against Quark's Google Play deployment certificate SHA-256 fingerprint:

```text
5B:5C:4F:37:61:62:3C:DF:D8:2E:74:A2:2B:80:7C:1E:D1:FB:CB:A6:A7:7C:AD:05:5B:AF:9D:DD:51:AB:37:4E
```

### GrapheneOS

Quark works on GrapheneOS without Sandboxed Google Play. If you set GrapheneOS Exploit Protection's **Dynamic code loading via memory** to **Restricted** globally, leave **Settings → Apps → Quark → Exploit protection → Dynamic code loading via memory** set to **Allowed** (required by Flutter's Dart VM and FFI callback trampolines).

## Nix

Each release carries a flake that installs the released server on x86_64 and arm64 Linux:

```bash
nix profile add 'https://github.com/autobutler-org/quark/releases/latest/download/quark-nix.tar.gz#quark'
nix profile upgrade --refresh quark   # move to the newest release
```

Replace `latest/download` with `download/v<version>` to stay on one version.

In a NixOS or other flake, follow the `nix-release` branch, which gets one commit per release:

```nix
inputs.quark.url = "github:autobutler-org/quark/nix-release";
```

`flake.lock` pins the exact release and `nix flake update quark` moves to the newest one. Do not use the
`latest/download` address there: the lock records its hash, which stops matching at the next release. The default
branch does not work either, because it does not contain the built web app.

On NixOS, that flake's module runs Quark as a service beside the machine's other ones, with its user, a hardened
unit and a database in the host's PostgreSQL:

```nix
imports = [ inputs.quark.nixosModules.default ];
services.quark.enable = true;
```

It serves plain HTTP on port 8080 for the reverse proxy the machine already has. See
[docs/nixos-service.md](docs/nixos-service.md) for the options, an nginx virtual host, and using another PostgreSQL
server.

Without the module, Quark needs a PostgreSQL database, named in `QUARK_DATABASE_URL`. Backups also need `restic` and PostgreSQL's
`pg_dump` and `pg_restore` on the `PATH`, and some RAW photos need `exiftool`. Port 443 takes root or `CAP_NET_BIND_SERVICE`, so
pick a higher one to run as yourself:

```bash
QUARK_DATABASE_URL='postgres:///quark?host=/run/postgresql' HTTPS_PORT=8443 quark serve
```

## Getting started

**Prerequisites:** Go, Flutter, Make, [air](https://github.com/air-verse/air), sqlc, swag

```bash
git clone https://github.com/autobutler-org/quark.git # Include --recursive if you want to do OS image builds
cd quark
make setup
make generate
make build
```

### Run it locally

Backend with hot reload. Pick a mode — they differ in scheme *and* port:

```bash
make watch/backend         # plain HTTP  on http://localhost:8080
make watch/backend/secure  # HTTPS       on https://localhost (:443), self-signed cert
```

The secure mode generates a self-signed certificate on first boot. It is not
added to any trust store, so `curl` needs `-k` and browsers will warn; the
Flutter app skips chain verification for local addresses on purpose. Binding
`:443` requires root on Linux — see `AS_ROOT=1` below.

Without hot reload, `make serve/backend` and `make serve/backend/secure` are the
same two modes.

Frontend (web):

```bash
make serve/frontend
```

Frontend (mobile emulator):

```bash
make emulate          # default platform
make emulate/android  # or emulate/ios
make serve/frontend/mobile
```

#### Container

Runs a **published release**, not your working tree:

```bash
make build/docker                       # build the image for the latest released tag
make serve/docker                       # run it on http://localhost:8080
make serve/docker DOCKER_PORT=9000      # different host port
make serve/docker DOCKER_DATA=/abs/path # use a Quark directory on the host
make clean/docker                       # remove the container
```

It downloads the tarball for a tagged version, so it will not pick up local
changes — `make watch/backend` is still the development loop. Use this to check
the shipped artifact, to reproduce something a user reports on a specific
version, or to try Quark without a Go and Flutter toolchain.

State lives in the `quark-data` volume by default and persists between runs.
See [docs/container.md](docs/container.md) for Kubernetes, the uid 999 the data
directory must be owned by on Linux, and the rest.

> USB device mounting requires root on Linux, as does binding `:443` in secure
> mode. Use `AS_ROOT=1` with any backend target if you need it — e.g.
> `make watch/backend/secure AS_ROOT=1`.

Swagger UI is at `http://localhost:8080/swagger` in insecure mode, or
`https://localhost/swagger` in secure mode.

### Other useful commands

```bash
make check    # lint
make format   # format
make help     # all targets
```

## Docs

- [Dev Onboarding](docs/dev-onboarding.md)
- [Appliance Flashing (ODROID-N2+ & Raspberry Pi 4)](docs/appliance-flashing.md)
- [NixOS Service](docs/nixos-service.md)
- [Authentication](docs/auth.md)
- [Android Release](docs/android-release.md)
- [Release Process](docs/release.md)
- [Contributing](CONTRIBUTING.md)

## Contributing

We use linear commit history — one focused commit per PR is the norm. See [CONTRIBUTING.md](CONTRIBUTING.md) for the full rundown.

## License

MIT No Attribution (MIT-0). See [LICENSE](LICENSE).

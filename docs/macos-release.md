# macOS Release

<!-- cspell:ignore codesign notarytool provisionprofile tsnetbridge -->

How to build the Quark Mac app for the Mac App Store, and the disk image testers install.

One build is signed two ways:

| Package | Signed with | For |
|---|---|---|
| `build/macos-release/quark-v<version>-macos.pkg` | Apple Distribution, Mac Installer Distribution | The Mac App Store and TestFlight |
| `build/macos-release/quark-v<version>-macos.dmg` | Developer ID Application, then notarized by Apple | Testers, as a workflow artifact |

The Mac app uses the iOS app's bundle ID, `org.autobutler.quark`, and team, `4NK7MWUA57`, so both can live in one
App Store Connect record. [iOS App Store Release](./ios-release.md) covers what they share: the API key, the version
from the git tag, and why build numbers come from App Store Connect.

## Prerequisites

### 1. Certificates

Create these in Xcode > Settings > Accounts > team > Manage Certificates > `+`:

- **Apple Distribution**, the one iOS uses, signs the app for the store.
- **Mac Installer Distribution** signs the `.pkg` around it. In Keychain Access it is named
  `3rd Party Mac Developer Installer`.
- **Developer ID Application** signs the app and the `.dmg` for testers. Only the team's Account Holder can create it.

### 2. Provisioning profile

At <https://developer.apple.com/account/resources/profiles>, create a **Mac App Store Connect** profile for
`org.autobutler.quark` with the Apple Distribution certificate, and save it as:

```text
~/.config/quark/macos-app-store.provisionprofile
```

Set `MACOS_PROVISIONING_PROFILE` to keep it somewhere else. The `.dmg` needs no profile.

Chat alerts while Quark is closed need a second profile, also **Mac App Store Connect** and with the same certificate,
for `org.autobutler.quark.NotificationServiceExtension`:

```text
~/.config/quark/macos-notification-service-app-store.provisionprofile
```

Without it the package still builds, and Quark on a Mac shows chat alerts only while it is open. With it, the app's own
profile must allow push notifications too. If `macos-package.bash` says it does not, turn on **Push Notifications** for
`org.autobutler.quark` and create that profile again. The `.dmg` never has these alerts
([Push notifications](./architecture/push-notifications.md#on-a-mac)).

### 3. App Store Connect API key

The same key and `.env` lines as [iOS](./ios-release.md#2-app-store-connect-api-key). Uploading, choosing a build
number and notarizing all use it.

### Check everything at once

```bash
make check/frontend/macos/release         # the App Store package
./scripts/macos-package.bash check dmg    # the notarized disk image
```

## Building and uploading

```bash
make build/frontend/macos/pkg    # build, sign, package, verify
make publish/frontend/macos      # upload to App Store Connect

make build/frontend/macos/dmg    # build, sign, notarize, staple, verify
```

| Variable | What it does |
|---|---|
| `MACOS_SKIP_BUILD=1` | Package the app already in `build/macos`, for example the `.dmg` right after the `.pkg` |
| `MACOS_BUILD_NUMBER=N` | Use this build number instead of asking App Store Connect |
| `MACOS_UNSIGNED=1` | Build the `.dmg` with no certificate, named `-unsigned`. macOS blocks it on any other Mac |

Every package is verified before it is written: `scripts/check-macos-package.bash` opens it and checks that the app
is a release build, that its signature is intact, that a `.dmg` is notarized, and that it holds the real Go
`tsnetbridge` library for both architectures. Without that library the app works at home and never connects away from
it. To check a file by hand:

```bash
make check/frontend/macos/pkg MACOS_PKG=path
make check/frontend/macos/dmg MACOS_DMG=path
```

## Continuous integration

`.github/workflows/release-macos.yml` runs from `release.yml` on every `v*.*.*` tag, and by hand from the Actions tab
(uncheck **upload** to build without publishing). It keeps the packages as the `macos-release` artifact for 14 days.
The `.dmg` is not attached to the GitHub release.

### Secrets

The two packages are configured separately. With none of a package's secrets set, the job skips signing it and stays
green; with only some set, it fails and names the missing ones. When Developer ID is not configured, the job builds the
unsigned `.dmg` instead.

| Secret | Package | What it is |
|---|---|---|
| `MACOS_DIST_CERTS_P12_BASE64` | `.pkg` | base64 of one `.p12` holding Apple Distribution and Mac Installer Distribution |
| `MACOS_DIST_CERTS_PASSWORD` | `.pkg` | the password of that `.p12` |
| `MACOS_PROVISIONING_PROFILE_BASE64` | `.pkg` | base64 of the `.provisionprofile` |
| `MACOS_NOTIFICATION_SERVICE_PROVISIONING_PROFILE_BASE64` | `.pkg` | base64 of the notification extension's `.provisionprofile`. Optional: without it, no chat alerts while Quark is closed |
| `MACOS_DEVELOPER_ID_CERT_P12_BASE64` | `.dmg` | base64 of the Developer ID Application `.p12` |
| `MACOS_DEVELOPER_ID_CERT_PASSWORD` | `.dmg` | the password of that `.p12` |
| `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`, `APP_STORE_CONNECT_PRIVATE_KEY` | both | the API key the iOS release already uses |

To make a `.p12`, select each certificate **and its private key** in Keychain Access, then right-click > Export. Then:

```bash
base64 -i Certificates.p12 | gh secret set MACOS_DIST_CERTS_P12_BASE64
```

Certificates and profiles expire. A release that starts failing at **Prepare code signing** usually needs new ones.

## Troubleshooting

### `no valid '...' certificate for team 4NK7MWUA57`

The certificate is missing, expired, or was exported without its private key. `security find-identity -v` lists the
valid ones.

### `notarization ended as Invalid`

Apple's log, printed above the error, names each file it refused. The usual cause is code inside the app that
`scripts/macos-package.bash` did not sign.

## Before submitting for review

Tracked on #3243:

- [ ] Add the certificates, profile and secrets above.
- [ ] Add the macOS platform to the app's App Store Connect record.
- [ ] Mac screenshots, and the same privacy answers and **Try demo** review note as [iOS](./ios-release.md).

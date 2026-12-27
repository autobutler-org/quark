# Windows Release

<!-- cspell:ignore dlib makeappx msix msstore signtool tsnetbridge winget -->

How to build the Quark Windows app for the Microsoft Store, and the installer testers use.

One build is packaged two ways:

| Package | Signed with | For |
|---|---|---|
| `build/windows-release/quark-v<version>-windows-x64.msix` | nothing: the Store signs it | The Microsoft Store |
| `build/windows-release/quark-v<version>-windows-x64-setup.exe` | Azure Artifact Signing | Testers, as a workflow artifact |

Both need Windows 11 on x64, or on Arm, which emulates it. Neither asks for an administrator: the installer installs for
one user, under `%LOCALAPPDATA%\Programs\Quark`. Windows can show a SmartScreen warning for the installer, even a
signed one, until enough people have run it. It never does for a Store install.

The two are separate apps to Windows. A tester who moves to the Store version uninstalls the other one first and signs
in again. Uninstalling the Store version deletes its data. The installer's uninstaller leaves the data in
`%APPDATA%\Autobutler LLC`.

## Prerequisites

On the PC that packages, on top of what [building the app](./dev-onboarding.md) needs:

- The Windows 11 SDK, which has `makeappx` and `signtool`. Visual Studio's C++ workload installs it.
- Inno Setup 6, for the installer: `winget install JRSoftware.InnoSetup`

### 1. Microsoft Store identity

Partner Center > the app > **Product identity** lists these. They are part of every package, so not secret:

| Variable | Partner Center calls it |
|---|---|
| `WINDOWS_STORE_IDENTITY_NAME` | Package/Identity/Name |
| `WINDOWS_STORE_PUBLISHER` | Package/Identity/Publisher, which starts with `CN=` |
| `WINDOWS_STORE_PRODUCT_ID` | Store ID |

The app's reserved name and the account's publisher name must also match `DisplayName` (`Quark by AutoButler`) and
`PublisherDisplayName` (`Autobutler LLC`) in `windows/packaging/AppxManifest.xml`. Without the variables the package
builds with a stand-in identity, which the Store refuses.

### 2. Partner Center credentials

Uploading uses the [Microsoft Store CLI](https://learn.microsoft.com/windows/apps/publish/msstore-dev-cli/overview)
as a Microsoft Entra application. In Partner Center > Account settings, link the Entra tenant, then under User
management > Microsoft Entra applications add an application with the **Manager** role and create a key for it. That
gives `PARTNER_CENTER_TENANT_ID`, `PARTNER_CENTER_CLIENT_ID` and `PARTNER_CENTER_CLIENT_SECRET`.
`PARTNER_CENTER_SELLER_ID` is under Account settings > Legal info.

### 3. Azure Artifact Signing

The installer is signed with a key that stays in Azure. In an
[Artifact Signing](https://learn.microsoft.com/azure/artifact-signing/) account, create a **Public Trust** certificate
profile, then an Entra application with the **Artifact Signing Certificate Profile Signer** role on it.

| Variable | What it is |
|---|---|
| `WINDOWS_SIGNING_ENDPOINT` | the account's region, such as `https://eus.codesigning.azure.net/` |
| `WINDOWS_SIGNING_ACCOUNT`, `WINDOWS_SIGNING_PROFILE` | the names of the account and the profile |
| `WINDOWS_SIGNING_DLIB` | the path of `Azure.CodeSigning.Dlib.dll` from the `Microsoft.ArtifactSigning.Client` NuGet package. CI downloads it. |
| `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET` | the Entra application. `az login` works instead. |

### Check everything at once

```bash
./scripts/windows-package.bash check msix
./scripts/windows-package.bash check installer
```

## Building and uploading

In Git Bash:

```bash
make build/frontend/windows/msix         # build and package for the Store
make publish/frontend/windows            # upload it to a draft submission

make build/frontend/windows/installer    # build, sign, package
```

| Variable | What it does |
|---|---|
| `WINDOWS_SKIP_BUILD=1` | Package the bundle already in `build/windows`, for example the installer right after the `.msix` |
| `WINDOWS_UNSIGNED=1` | Build the installer with no certificate, named `-unsigned` |

The version is the most recent git tag, or `BUILD_NAME=X.Y.Z`.

`scripts/check-windows-app.bash` runs before either package is written. It fails unless the bundle is a release build,
holds the real Go `tsnetbridge.dll`, and carries the Visual C++ runtime, which a new PC does not have. Without the real
library the app works at home and never connects away from it. To run the same check on a finished package:

```bash
make check/frontend/windows/msix WINDOWS_MSIX=path
make check/frontend/windows/installer WINDOWS_INSTALLER=path
```

The second one installs the app into a temporary directory and uninstalls it, so it refuses to run on a PC that already
has Quark installed.

## Continuous integration

`.github/workflows/release-windows.yml` runs from `release.yml` on every `v*.*.*` tag, and by hand from the Actions tab
(uncheck **upload** to build without publishing). It keeps the packages as the `windows-release` artifact for 14 days.
The installer is not attached to the GitHub release, because an installed copy has no way to update itself.
`build-windows` in `build.yml` packages and checks both on every pull request that touches the app, with the installer
unsigned.

An upload stops at a draft submission. Someone submits it in Partner Center, and it goes to everyone once it passes
certification.

### Secrets

The two packages are configured separately. With none of a package's secrets set, the job skips that step and stays
green; with only some set, it fails and names the missing ones. When signing is not configured, the job builds the
unsigned installer instead.

| Secret | For |
|---|---|
| `WINDOWS_STORE_PRODUCT_ID`, `WINDOWS_STORE_IDENTITY_NAME`, `WINDOWS_STORE_PUBLISHER` | the Store |
| `PARTNER_CENTER_TENANT_ID`, `PARTNER_CENTER_SELLER_ID`, `PARTNER_CENTER_CLIENT_ID`, `PARTNER_CENTER_CLIENT_SECRET` | the Store |
| `WINDOWS_SIGNING_ENDPOINT`, `WINDOWS_SIGNING_ACCOUNT`, `WINDOWS_SIGNING_PROFILE` | the installer |
| `WINDOWS_SIGNING_TENANT_ID`, `WINDOWS_SIGNING_CLIENT_ID`, `WINDOWS_SIGNING_CLIENT_SECRET` | the installer, as the `AZURE_*` variables above |

Client secrets expire. A release that starts failing at the upload or the installer usually needs a new one.

## Troubleshooting

### `the Microsoft Store refuses a version that starts with 0`

It does, so nothing before 1.0.0 can go there. Add the Store secrets when 1.0.0 is next, or every 0.x release fails at
the upload.

### `This seems to be your first submission for this app`

The CLI only updates an app that has been submitted before. Upload the first `.msix` in Partner Center by hand.

## Before submitting for review

Tracked on #3983:

- [ ] Open the Partner Center account, reserve the app name, and add the secrets above.
- [ ] Make the first submission by hand, with screenshots, and the same privacy answers and **Try demo** review note as
      [iOS](./ios-release.md).
- [ ] Explain `runFullTrust` when the submission asks: it is what every desktop app packaged for the Store declares.
- [ ] Install from the Store on a clean Windows 11 PC with a standard account.

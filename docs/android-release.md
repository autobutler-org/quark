# Android Play Store Release

How to build and publish the Quark Android app to Google Play from a local machine.

For *development* setup (running on a device or emulator), see
[Dev Onboarding](./dev-onboarding.md) and `make emulate/android`. This document is only
about shipping to Play.

This pipeline builds an AAB for Google Play and a local-testing APK as workflow
artifacts. On tagged releases, after Google Play processes the uploaded AAB, CI
automatically downloads Play's generated universal APK, verifies its deployment
certificate fingerprint and that Play's automatic protection (`com.pairip`) is absent,
computes its SHA-256 checksum, and attaches the APK and checksum files to the
GitHub Release for Obtainium and direct installs. Never publish the locally built APK
directly; see [The APK built here is not distributable](#the-apk-built-here-is-not-distributable).

## Identifiers

| Thing | Value |
|---|---|
| `applicationId` | `org.autobutler.quark` |
| Gradle `namespace` | `org.autobutler` |
| Play listing name | Quark by AutoButler |
| Home screen name | Quark |
| Default track | `internal` |

`applicationId` matches the iOS bundle ID. `namespace` is the Kotlin/R-class package and
stays `org.autobutler`; the two are independent, and the sources do not move.

**`applicationId` is permanent.** Play identifies an app by it forever. Changing it after
the first upload means a new listing with no installs, no reviews and no upgrade path for
existing users.

## Signing keys

Android will not install an update signed by a different key than the installed app, so
signing outlives every other decision here. Two different keys are involved, and confusing
them is the most expensive mistake available in this document.

| Key | Who holds it | What it signs |
|---|---|---|
| **Upload key** | us — `quark-release.jks` | the AAB we hand to Play, and nothing users ever see |
| **App signing key** | Google | what Play actually installs on devices |

Play verifies our upload key, strips that signature, and re-signs with the app signing key
it holds. Every AAB must be signed with the upload key or the upload is rejected outright.

### Create the upload keystore

```bash
keytool -genkeypair \
  -keystore quark-release.jks \
  -alias quark-upload \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -dname "CN=Quark, O=Autobutler LLC, C=US"
```

`keytool` defaults to PKCS12, which holds **one** password — the key password and the
store password must be identical. Set them the same; the CI script fails explicitly if
they differ, because Gradle will not tolerate the mismatch even though `keytool` shrugs at
it.

Keep the keystore out of the repo. `android/.gitignore` covers `key.properties`,
`**/*.keystore` and `**/*.jks`, so a stray copy will not be committed by accident.

### Google holds the app signing key

New apps are enrolled in Play App Signing automatically, with **quantum-ready hybrid
signing using Google-generated keys**. That is what Quark uses. Providing a copy of our own
app signing key instead was possible at app creation and was deliberately not taken.

Three certificates are downloadable from Play Console > Test and release > Setup > App
signing:

| Certificate | Algorithm | Role |
|---|---|---|
| `deployment_cert.der` | RSA | what pre-Android 17 devices verify |
| `hybrid_classical_cert.der` | RSA | classical half of the hybrid signature |
| `hybrid_pqc_cert.der` | ML-DSA-65 | post-quantum half of the hybrid signature |

These are **public certificates**. They contain no private key and nothing to leak — they
exist so anyone can verify what Play signed. Google holds the private keys, and the hybrid
scheme is not something an upload key could reproduce.

The practical consequences:

- **Losing the upload key is recoverable.** Request an upload key reset in the Play
  Console, generate a new keystore, and updates keep flowing to installed users, because
  the app signing key is untouched. Still back it up — a reset is support friction, not a
  disaster, and it is avoidable.
- **The fingerprint to publish** for anyone verifying a sideloaded download is the
  *deployment certificate's*, not the upload key's. Users verify what Play signed.
- **CI's printed fingerprint** should be compared against Play's **upload** certificate,
  never the app signing one. They are supposed to differ.

### The APK built here is not distributable

`make build/frontend/android/apk` produces an APK signed with the **upload key**. Play
installs a build signed with the **app signing key**. Those signatures do not match, and
Android treats a different signature as a different app.

**Anyone who installs this APK cannot then take a Play update.** They would have to
uninstall first, losing local app data. Do not put it on a release page, a website, or in
front of a user. It is for installing on your own device to check a build.

The APK for direct distribution has to come *from* Play, after it processes the bundle:

- Play Console > Test and release > Latest releases and bundles > select the bundle >
  **Downloads** tab > signed universal APK, or
- the Play Developer API, `generatedapks.list` and `generatedapks.download`.

That APK carries the app signing key's signature, so a Play install and a sideloaded
install remain the same app and users can move between them. `make download/frontend/android/play-apk`
(`scripts/android-download-play-apk.bash`) automates pulling this APK, verifying its
signing certificate matches Play's deployment certificate, and writing its `.sha256`
and `SHA256SUMS` checksum files — see [Direct distribution (Obtainium, checksums, and F-Droid)](#direct-distribution-obtainium-checksums-and-f-droid).

### `android/key.properties`

Gitignored, read by `android/app/build.gradle.kts`. Create it once locally:

```properties
storeFile=/absolute/path/to/quark-release.jks
storePassword=...
keyAlias=quark-upload
keyPassword=...
```

A relative `storeFile` resolves against `android/`, not the repo root.

**Without this file the release build falls back to the Android debug key**, so
`flutter run --release` still works for a developer with no keystore. Gradle prints a
line saying so. Play rejects debug-signed uploads, so that build can never be published by
accident.

## The first release is uploaded by hand

Play requires an **AAB** for a new app — a standalone APK is not accepted as a first
release — and the very first one has to go through the Play Console by hand. This is a
one-time step. Once it is done the app is no longer a *draft app*, and every subsequent
tag publishes automatically through the Play Developer API — see [Publishing](#publishing).

1. Run the build, or download the `android-aab` artifact from a
   [release-android workflow run](../../../actions/workflows/release-android.yml).
2. Play Console > Test and release > Internal testing > Create new release.
3. Upload `quark-v<version>.aab`.

The app signing key is Google's and is set up automatically — see
[Google holds the app signing key](#google-holds-the-app-signing-key). Before or right
after the first upload, confirm **Automatic protection** is off in Play Console so the
generated universal APK works outside Google Play — see
[Leave automatic protection off in Play Console](#leave-automatic-protection-off-in-play-console).
Upload the **AAB**, never the APK from `build/android-release/`.

## Building

```bash
make check/frontend/android/release   # prerequisites, before a long Gradle run
make build/frontend/android/aab       # signed AAB, for the Play Console
make build/frontend/android/apk       # signed universal APK, for direct install
```

Both land in `build/android-release/` under their published names:

| File | Goes to |
|---|---|
| `quark-v<version>.aab` | Play, via `make publish/frontend/android` (by hand for the first release only) |
| `quark-v<version>-universal.apk` | your own device, for testing only |

The APK is **not** publishable — see
[The APK built here is not distributable](#the-apk-built-here-is-not-distributable). The
name is nonetheless kept stable and predictable, because direct distribution will need one
Obtainium can match with a regex, and changing the pattern later breaks update detection
for everyone already tracking it.

Builds are near-silent by default: the Makefile sets `.SILENT:`, and Flutter prints a
single spinner line while Gradle runs. To see what is happening:

```bash
make build/frontend/android/aab FLUTTER_VERBOSE=1
```

Each build target verifies its own artifact is a genuine release build before handing it
over — see [Debug build shipped to a store](#debug-build-shipped-to-a-store). To check one
by hand:

```bash
make check/frontend/android/aab                    # newest AAB in the output dir
make check/frontend/android/apk ANDROID_APK=path   # a specific one
```

A universal APK, not per-ABI splits: one file is simpler to install by hand, and direct
distribution will want a single asset to match rather than three to choose between. The
size cost never reaches Play users — Play serves per-device APKs generated from the AAB
regardless.

## Publishing

```bash
make publish/frontend/android                            # to the internal track
make publish/frontend/android ANDROID_TRACK=internal,alpha,beta   # several at once
make publish/frontend/android ANDROID_TRACK=alpha,beta ANDROID_PUBLISH_VERSION_CODE=7803   # one Play already has
make publish/frontend/android ANDROID_PUBLISH_DRY_RUN=1  # prove it works, publish nothing
```

`scripts/android-publish.bash` uploads the newest AAB in `build/android-release/` and
releases it on one or more Play tracks. With `ANDROID_PUBLISH_VERSION_CODE` it uploads
nothing and releases a bundle Play already has. It talks to the Play Developer API v3
directly with `curl` and `openssl` via the shared service-account OAuth2 JWT helper in
`scripts/android-play-auth.bash` — no fastlane, no `gcloud`, matching how the iOS scripts
authenticate.

The API works in *edits*: open one, upload into it, point each track at the uploaded
versionCode, then commit. Nothing reaches testers until that commit, and any failure
abandons the edit, so a half-finished attempt never blocks a retry. `ANDROID_PUBLISH_DRY_RUN=1`
does everything except the commit — the way to prove credentials and the bundle are good
without consuming anything.

The package name is read from `android/app/build.gradle.kts` rather than configured
separately, so the two cannot disagree about which listing is being published to.

### Tracks and review

| Play Console | `ANDROID_TRACK` | Google reviews it |
|---|---|---|
| Internal testing | `internal` | no, in most cases |
| Closed testing | `alpha` | yes |
| Open testing | `beta` | yes; anyone can find and join it on Google Play |
| Production | `production` | yes |

Committing normally cancels a review that is in progress and sends the new release
instead, so tagging several times a day could keep a review from ever finishing. A release
to any track but `internal` therefore asks Play to refuse the commit while an earlier one
is in review (`changesInReviewBehavior=ERROR_IF_IN_REVIEW`):

- With `ANDROID_PUBLISH_VERSION_CODE`, the release is skipped and the command succeeds.
  The next release goes out once the review is over.
- With an upload, the command fails and nothing is published, `internal` included. Upload
  to `internal` and promote it later.

An internal-only release commits the plain way, so it never waits for a review. Google
documents that a plain commit cancels the changes in review, and does not say whether an
internal-only one is exempt. To find out, tag a release while closed or open testing is in
review: if the `publish-testing-tracks` job says it skipped, the review survived the
internal release.

### Release notes

`ANDROID_RELEASE_NOTES=path` adds plain text notes in `en-US`, at most 500 characters.
`scripts/store-release-notes.bash --tag v0.78.3 --max-chars 500` writes them from a GitHub
release: the part above "What's Changed", or the feature and fix titles when there is none,
without the Markdown. Notes that are too long end with a link to the release.

### Service account

Publishing authenticates as a Google Cloud service account, not as you.

1. In the Google Cloud project linked to your Play Console, enable the **Google Play
   Android Developer API**.
2. IAM & Admin > Service Accounts > create one, then Keys > Add key > JSON. Save it as
   `~/.config/quark/play-service-account.json`, or set the whole file's contents as
   `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`.
3. Play Console > Users and permissions > Invite new users, using the service account's
   `client_email`. Grant it **Release manager** on this app.

Permission changes are not instant. A newly granted service account can return `403` for a
while before Play catches up; if the credentials are right, wait and retry rather than
re-issuing the key.

Keep the JSON out of the repo. It is a credential in its own right — anyone holding it can
publish to your listing.

## Continuous integration

`.github/workflows/release-android.yml` builds on an `ubuntu-latest` runner — Android
builds are Linux-native, so unlike iOS this costs no macOS runner minutes. It runs
automatically as a job in `release.yml` on any `v*.*.*` tag push, after the GoReleaser job
succeeds, and can also be triggered by hand from the Actions tab.

Every run produces both build artifacts as workflow artifacts, and a tag run publishes the
AAB to the internal track with the GitHub release's notes. A manual run can clear the
**upload** checkbox to build and verify without publishing, which is how to exercise the
pipeline without consuming a versionCode. Either way, download `android-aab` from the run
if you need the file itself.

When `release_tag` is set (automatically passed as `github.ref_name` by `release.yml` on
`v*.*.*` tag releases) and `upload` is true, a separate `attach-android-apk` job runs
after `release-android` finishes publishing. That job keeps `contents: write` isolated
from the main build job (which stays at `contents: read`), runs
`make download/frontend/android/play-apk` to pull Play's generated universal APK,
verifies its signing certificate against Play's deployment certificate, generates the
`.sha256` and `SHA256SUMS` checksums, and uploads all five files (`quark-v<version>-universal.apk`,
`quark-android-universal.apk`, their `.sha256` files, and `SHA256SUMS`) to the GitHub Release via
`gh release upload --clobber`. When the repository variable `FDROID_REPO_ENABLED` is set to
`true`, a downstream `publish-fdroid-repo` job downloads that verified APK artifact, builds and
signs the static self-hosted F-Droid repository (`index-v1.jar` and `index-v2.json`), and uploads
it to DigitalOcean Spaces (`https://quark.releases.autobutler.org/fdroid/repo/`) and the Azure
Blob Storage mirror. The upload-key APK built by `make build/frontend/android/apk`
remains a workflow artifact only and is never attached to a GitHub Release or F-Droid repository.

CI runs the same `make` targets as a local build, so the two cannot drift. The only
difference is where the keystore comes from: locally `android/key.properties` is a file you
created, while CI writes it from secrets and deletes it again.

### Closed and open testing on every tag

The `publish-testing-tracks` job sends each tagged release on to closed and open testing.
It is off until the repository variable `PLAY_TESTING_TRACKS` names the tracks. Before
setting it, in the Play Console:

1. Finish the setup tasks on the app's dashboard.
2. Closed testing: add testers and choose countries.
3. Open testing: choose countries. A personal developer account created after November 13,
   2023 needs production access first, which takes a closed test with at least 12 testers
   opted in for 14 days in a row.

```bash
gh variable set PLAY_TESTING_TRACKS --repo autobutler-org/quark --body alpha        # closed
gh variable set PLAY_TESTING_TRACKS --repo autobutler-org/quark --body alpha,beta   # and open
gh variable delete PLAY_TESTING_TRACKS --repo autobutler-org/quark                  # off again
```

The next tag uses the new value. To send out a version that is already tagged, run
`make publish/frontend/android` with `ANDROID_PUBLISH_VERSION_CODE`. The job runs after
the internal release and apart from it, so a track that is not ready fails this job alone.

### Secrets

All five are required — the workflow declares them so, so a tagged release fails outright
if one is missing. Add them under Settings > Secrets and variables > Actions.

| Secret | What it is |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | base64 of `quark-release.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | the keystore password |
| `ANDROID_KEY_ALIAS` | the key alias, `quark-upload` |
| `ANDROID_KEY_PASSWORD` | the key password (same as the store password, for PKCS12) |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | the whole service account JSON key file |

```bash
base64 -i quark-release.jks | gh secret set ANDROID_KEYSTORE_BASE64 --repo autobutler-org/quark
gh secret set GOOGLE_PLAY_SERVICE_ACCOUNT_JSON --repo autobutler-org/quark \
  < ~/.config/quark/play-service-account.json
```

`scripts/android-ci-signing.bash` proves all four signing secrets actually open the key
before any build starts, and names the one that is wrong. It also prints the key's SHA-256
fingerprint. Compare it against the **upload** certificate shown under Test and release >
Setup > App signing — not the app signing certificate, which is Google's and is supposed to
differ. A mismatch there means CI holds the wrong keystore and Play will reject the
upload.

### Expiry

The upload keystore above is valid for 10000 days. Play rejects a signing certificate that
expires before 2033, which a shorter `-validity` would produce. The app signing key's
lifetime is Google's to manage. Nothing else here expires — unlike iOS, there are no
annually-renewed certificates or profiles.

## Versioning rules

Neither number lives in `pubspec.yaml` — it has no `version:` field at all.

The **versionName** comes from the most recent git tag with the leading `v` stripped:
`v0.33.1` builds `0.33.1`. A build cannot claim a version that was never released, and
there is no second place to remember to edit.

The **versionCode** is computed from that version as `major*10000 + minor*100 + patch`:

| Tag | versionCode |
|---|---|
| `v0.33.1` | 3301 |
| `v0.34.0` | 3400 |
| `v1.0.0` | 10000 |

```bash
make build/frontend/android/aab                          # both derived from the tag
BUILD_NAME=0.34.0 make build/frontend/android/aab        # override the version
ANDROID_BUILD_NUMBER=3402 make build/frontend/android/aab  # override the versionCode
```

Both build targets take the same overrides. Play requires versionCode to be **strictly
increasing, permanently**, and never frees a
consumed one. The obvious alternative is a trap: Flutter derives versionCode by stripping
non-digits from the build number, so passing the version alone gives `0.33.1` -> `331` and
then `1.0.0` -> `100`, which goes *backwards* at the 1.0 boundary and locks the app out of
Play. The positional formula is monotonic across that boundary and stays far below the
int32 cap of 2100000000 (good to version 209999.99.99).

`github.run_number` is not usable either: it is a per-workflow-file counter, so a tag
release and a standalone dispatch draw from different sequences.

If Play rejects an upload as a duplicate — typically after a failed publish that got far
enough to consume the code — pass `ANDROID_BUILD_NUMBER` explicitly, above the last one
Play accepted.

Both numbers need git tags present. `actions/checkout` is shallow by default and fetches
none, so the Android jobs set `fetch-tags: true`. Without them the build fails up front
rather than silently shipping `1.0.0`, which is what Flutter defaults to.

## What is already configured

In `android/app/build.gradle.kts`:

- `compileSdk`, `minSdk` and `targetSdk` are pinned to `36`, `24` and `36` rather than read
  from `flutter.*`, so upgrading the Flutter SDK cannot silently move the levels a
  published app is compiled and tested against. Play enforces a rolling minimum
  `targetSdk`; raising these stays a deliberate commit.
- A `release` signing config, present only when `key.properties` exists.

In `android/app/src/main/AndroidManifest.xml`:

- `usesCleartextTraffic="true"` with a `networkSecurityConfig`, because the app talks to a
  self-hosted server over plain HTTP on the LAN.

## Direct distribution (Obtainium, checksums, and F-Droid)

### Automated Play-generated universal APK flow

```bash
make download/frontend/android/play-apk                                   # latest tag
make download/frontend/android/play-apk BUILD_NAME=0.36.0                 # explicit version
make download/frontend/android/play-apk ANDROID_PUBLISH_DRY_RUN=1         # poll Play only
```

`scripts/android-download-play-apk.bash` authenticates with the same service-account JWT
helper (`scripts/android-play-auth.bash`) as `scripts/android-publish.bash`:

1. Polls `GET /applications/{packageName}/generatedApks/{versionCode}` until Google Play
   finishes processing the uploaded AAB and exposes `generatedUniversalApk.downloadId`
   (bounded by `--poll-seconds`, default 300s).
2. Downloads the universal APK via
   `GET /applications/{packageName}/generatedApks/{versionCode}/downloads/{downloadId}:download?alt=media`.
3. Verifies the downloaded APK's signing certificate fingerprint (via `apksigner` when
   installed, falling back to `keytool`) against Play's deployment certificate SHA-256:
   ```text
   5B:5C:4F:37:61:62:3C:DF:D8:2E:74:A2:2B:80:7C:1E:D1:FB:CB:A6:A7:7C:AD:05:5B:AF:9D:DD:51:AB:37:4E
   ```
   A mismatch aborts before writing output, so an upload-key or tampered APK can never be
   attached to a GitHub Release.
4. Verifies the APK contains no `com.pairip` wrapper or
   `com.android.vending.CHECK_LICENSE` permission from Google Play's automatic
   protection, aborting before writing output if either is present — see
   [Leave automatic protection off in Play Console](#leave-automatic-protection-off-in-play-console).
5. Verifies the APK retains all seven `drawable/audio_service_*` media
   notification icons kept by `android/app/src/main/res/raw/keep.xml` (#6000,
   #6006), aborting before writing output if resource shrinking stripped any of
   them.
6. Writes the release assets into `build/android-play-release/` (kept separate from
   `build/android-release/` where the upload-key test APK lives):
   - `quark-v<version>-universal.apk` — versioned filename matched by Obtainium's regex
     `quark-v.*-universal\.apk$`
   - `quark-v<version>-universal.apk.sha256` — portable `<sha256>  <filename>` checksum
     verified with `sha256sum -c` (Linux) or `shasum -a 256 -c` (macOS)
   - `quark-android-universal.apk` — stable latest-APK copy (intentionally omitting `-v` so
     Obtainium's `quark-v.*-universal\.apk$` filter continues to match strictly
     `quark-v<version>-universal.apk`), giving direct links and QR codes a permanent
     latest-release URL at
     `https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk`
   - `quark-android-universal.apk.sha256` — portable `<sha256>  quark-android-universal.apk`
     checksum
   - `SHA256SUMS` — checksum lines for both `quark-v<version>-universal.apk` and
     `quark-android-universal.apk` under the conventional name. It covers the Android APK
     assets only

`make test/frontend/android/distribution` tests the publish and download scripts against a mock Play API, and
that `release-android.yml` attaches all five files. CI runs it in `check.yml`.

### Obtainium import & GrapheneOS notes

- **One-tap Obtainium import:**
  **[Add to Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/%7B%22id%22%3A%22org.autobutler.quark%22%2C%22url%22%3A%22https%3A%2F%2Fgithub.com%2Fautobutler-org%2Fquark%22%2C%22author%22%3A%22AutoButler%22%2C%22name%22%3A%22Quark%22%2C%22additionalSettings%22%3A%22%7B%5C%22apkFilterRegEx%5C%22%3A%5C%22quark-v.*-universal%5C%5C%5C%5C.apk%24%5C%22%7D%22%7D)**
  opens Obtainium with `https://github.com/autobutler-org/quark` and
  `apkFilterRegEx` (`quark-v.*-universal\.apk$`) pre-filled, above the manual steps in
  `README.md`.
- **Permanent direct download URL:**
  `https://github.com/autobutler-org/quark/releases/latest/download/quark-android-universal.apk`
  (paired with `quark-android-universal.apk.sha256`) always resolves to the newest
  Play-signed universal APK.
- **GrapheneOS:** Quark runs without Sandboxed Google Play. Users who set GrapheneOS
  Exploit Protection's **Dynamic code loading via memory** to **Restricted** globally must
  leave **Settings → Apps → Quark → Exploit protection → Dynamic code loading via memory**
  set to **Allowed** (required by Flutter's Dart VM and FFI callback trampolines).

### Self-hosted F-Droid repository

```bash
make publish/frontend/android/fdroid ANDROID_FDROID_LOCAL_ONLY=1   # build & sign locally (ephemeral key if secrets unset)
make publish/frontend/android/fdroid                               # build, sign, and upload to Spaces (+ Azure mirror)
```

`scripts/android-publish-fdroid-repo.bash` stages an `fdroidserver` workspace under
`build/android-fdroid-repo/` (`config.yml`, `metadata/org.autobutler.quark.yml` with `MIT-0`
license and `assets/quark.png` icon), verifies the input `quark-v<version>-universal.apk`
carries Google Play's deployment certificate, runs `fdroid update` to build and sign
`index-v1.jar`, `index-v2.json`, and `entry.jar`, verifies the staged APK bytes were not
altered, and uploads `repo/` to DigitalOcean Spaces
(`s3://autobutler-quark-releases/fdroid/repo/`, served at
`https://quark.releases.autobutler.org/fdroid/repo/`) and — when `AZURE_STORAGE_SAS_TOKEN`
is set — mirrors to Azure Blob Storage
(`https://quarkrelease.blob.core.windows.net/releases/fdroid/repo/`). APKs and icons upload
before `index-v2.json` and the signed `.jar` entrypoints (without `--delete`) so F-Droid
clients never observe a dangling index.

#### 1. Generate the F-Droid repository signing keystore

This keystore signs **only the F-Droid repository index** (`index-v1.jar` and `entry.jar`),
never the APK itself (which keeps Google Play App Signing's certificate). Keep it separate
from `quark-release.jks`:

```bash
keytool -genkeypair \
  -storetype PKCS12 \
  -keystore quark-fdroid-repo.p12 \
  -alias quark-fdroid-repo \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -dname "CN=Quark F-Droid Repository, O=Autobutler LLC, C=US"
```

Read the repository certificate's 64-hex SHA-256 fingerprint (used in `?fingerprint=...`
client onboarding links):

```bash
keytool -list -v -keystore quark-fdroid-repo.p12 -alias quark-fdroid-repo \
  | sed -n 's/^[[:space:]]*SHA256:[[:space:]]*//p' | tr -d ':[:space:]'
```

#### 2. Configure GitHub secrets and enable `FDROID_REPO_ENABLED`

`publish-fdroid-repo` in `.github/workflows/release-android.yml` is gated on
`vars.FDROID_REPO_ENABLED == 'true'`, so tagged releases succeed both before and after the
repository keystore is configured. Set the secrets first, then flip `FDROID_REPO_ENABLED`:

| Name | Kind | Required when enabled | Purpose |
|---|---|---|---|
| `FDROID_REPO_KEYSTORE_BASE64` | Secret | yes | base64 of `quark-fdroid-repo.p12` |
| `FDROID_REPO_KEYSTORE_PASSWORD` | Secret | yes | password protecting the repository keystore |
| `FDROID_REPO_KEY_ALIAS` | Secret | yes | key alias inside the keystore (`quark-fdroid-repo`) |
| `FDROID_REPO_KEY_PASSWORD` | Secret | yes | key password (same as store password for PKCS12) |
| `SPACES_ACCESS_KEY_ID` | Secret | yes | DigitalOcean Spaces access key (`autobutler-quark-releases`) |
| `SPACES_SECRET_ACCESS_KEY` | Secret | yes | DigitalOcean Spaces secret key |
| `AZURE_STORAGE_SAS_TOKEN` | Secret | optional | Azure Blob Storage SAS token (`quarkrelease` bridge mirror) |
| `FDROID_REPO_ENABLED` | Variable | set to `true` | runs `publish-fdroid-repo` on tagged releases |

```bash
base64 -i quark-fdroid-repo.p12 | gh secret set FDROID_REPO_KEYSTORE_BASE64 --repo autobutler-org/quark
gh secret set FDROID_REPO_KEYSTORE_PASSWORD --repo autobutler-org/quark
gh secret set FDROID_REPO_KEY_ALIAS --repo autobutler-org/quark --body quark-fdroid-repo
gh secret set FDROID_REPO_KEY_PASSWORD --repo autobutler-org/quark
gh variable set FDROID_REPO_ENABLED --repo autobutler-org/quark --body true
```

#### 3. Client onboarding URLs

Users of F-Droid, Droid-ify, and Neo Store add the repository via:

- **HTTPS URL:** `https://quark.releases.autobutler.org/fdroid/repo`
- **One-tap / pinned fingerprint link:**
  `fdroidrepos://quark.releases.autobutler.org/fdroid/repo?fingerprint=<64-HEX-REPO-SHA256>`
  (or `https://quark.releases.autobutler.org/fdroid/repo?fingerprint=<64-HEX-REPO-SHA256>`)

### Leave automatic protection off in Play Console

Leave **Automatic protection** turned **off** in Play Console (under **Protected with
Play > Automatic protection**, previously **Test and release > App integrity** — keep
**Installer check** and every other automatic protection option disabled, and do not
enable protection per release under **App bundle enhancements**).

When automatic protection is on, Google Play rewrites the APKs it generates from our
AAB — including the signed universal APK attached to GitHub Releases — setting
`com.pairip.application.Application` as the application class and injecting
`com.pairip.licensecheck.LicenseActivity` and the `com.android.vending.CHECK_LICENSE`
permission (#6019). An APK carrying that wrapper checks at launch that it was installed
from Google Play and refuses to run otherwise, breaking Obtainium installs, direct APK
downloads, and devices without Google Play Store (#1602).

Turning the setting off only affects bundles Play processes *after* the change; APKs
generated from earlier `versionCode`s keep the wrapper. After changing the setting in Play
Console, upload a new bundle with a higher `versionCode`.

`scripts/android-download-play-apk.bash` inspects `AndroidManifest.xml`, `classes*.dex`,
and the archive entry names of the downloaded universal APK and fails before writing
output if `com.pairip` or `com.android.vending.CHECK_LICENSE` is present, so
`attach-android-apk` goes red rather than publishing a broken APK to a GitHub Release.

### FOSS / no-Google-Services guard

```bash
make check/frontend/android/foss
```

`scripts/check-android-foss.bash` runs in `make check/frontend` and in CI (`check.yml`)
to assert that `pubspec.yaml`, `pubspec.lock`, and `android/` contain zero Firebase,
`com.google.gms`, `play-services`, or `google-services` dependencies. This keeps Quark
running cleanly on degoogled Android (GrapheneOS, LineageOS without GApps) and preserves
future F-Droid eligibility.

### F-Droid signing-lineage decision

- **Obtainium via GitHub Releases (primary non-Google channel — shipped):** Pulls the
  Play-generated universal APK directly from GitHub Releases with zero extra server
  infrastructure. Because it carries Google Play's app signing key, users can move freely
  between Obtainium and Google Play without uninstalling or losing local app data.
- **Official F-Droid repository (deferred):** F-Droid builds from source on its own
  infrastructure and signs every APK with F-Droid's own key. That introduces a **third
  signing lineage** incompatible with both Google Play and Obtainium — switching to or
  from official F-Droid would always require uninstalling the app first. Keeping the FOSS
  CI guard in place ensures we do not accidentally block F-Droid (or IzzyOnDroid) if we
  decide to support a separate F-Droid lineage later.
- **Self-hosted F-Droid repository (shipped, gated on `FDROID_REPO_ENABLED=true`):** Publishes a
  static self-hosted F-Droid repo index (`https://quark.releases.autobutler.org/fdroid/repo`)
  serving the same Play-signed universal APKs, giving F-Droid, Droid-ify, and Neo Store
  clients repository discovery and automatic updates while preserving the single
  Play/Obtainium signing lineage.

## Troubleshooting

### `Version code N has already been used`

Play has seen that versionCode and will never free it. Pass a higher one:

```bash
make build/frontend/android/aab ANDROID_BUILD_NUMBER=<higher>
```

### `Release app bundle failed to strip debug symbols from native libraries`

Misleading message: the NDK is fine and Gradle reported `BUILD SUCCESSFUL`. The real cause
is on the preceding line of `--verbose` output:

```
Failed to find cmdline-tools when checking final appbundle for debug symbols.
```

`flutter build appbundle` verifies the finished bundle with `apkanalyzer`, which ships in
the Android SDK's **cmdline-tools** package. Without it the build fails at the very end,
after the whole Gradle run, pointing at the NDK instead of the missing package.
`flutter doctor` reports it as "cmdline-tools component is missing".

```bash
sdkmanager --install 'cmdline-tools;latest'
```

or Android Studio > Settings > Languages & Frameworks > Android SDK > SDK Tools > tick
**Android SDK Command-line Tools**.

`make check/frontend/android/release` checks for this up front, so the failure costs six
seconds rather than a full build.

### `Failed to read key ... from store`

The four signing values disagree. Run `make check/frontend/android/release` locally, or
look at the "Prepare code signing" step in CI — `scripts/android-ci-signing.bash` names
the specific secret at fault.

The most common cause is a PKCS12 keystore with a key password different from the store
password. PKCS12 supports only one; `keytool` ignores the mismatch with a warning, Gradle
does not.

### Debug build shipped to a store

The iOS pipeline shipped a debug build to TestFlight once. It installed and then refused
to launch. The Android failure mode is the same, and so is the cause.

**`FLUTTER_BUILD_MODE=debug` leaking into the build environment.** The bare `export` near
the top of the Makefile is not scoped to `.env` — GNU make applies it to *every* variable,
so `FLUTTER_BUILD_MODE ?= debug` reaches the environment of every recipe, and Flutter's
build backend reads it in preference to the real configuration. The build reports success.

`build/frontend/android/aab` pins the variable for its own recipe, exactly as the iOS
target does:

```make
build/frontend/android/aab: FLUTTER_BUILD_MODE := release
```

The other frontend targets pass `--$(FLUTTER_BUILD_MODE)` and stay self-consistent; only
the two release targets hardcode `--release`, which is why they alone can diverge. CI never
hits this — there is no `.env` on a runner, so the `export` block never activates.

To confirm the variable is clean:

```bash
make --eval='p:; @env | grep FLUTTER_BUILD_MODE' p    # should print nothing
```

How to tell an AAB apart:

| | debug | release |
|---|---|---|
| `base/assets/flutter_assets/kernel_blob.bin` | present | absent |
| `base/lib/<abi>/libapp.so` | absent | present, tens of MB |

An APK nests the same entries one level higher (`lib/<abi>/libapp.so`).
`make check/frontend/android/aab` and `make check/frontend/android/apk` check both
conditions, and each build target runs its own check automatically.

## Before submitting for review

Getting a build onto the internal track is not the same as passing review. Play review is
tracked separately; the known outstanding items are:

- [ ] **Data Safety form** — must tell the same "we collect nothing" story as the iOS
      `PrivacyInfo.xcprivacy` manifest and [`docs/privacy-policy.md`](./privacy-policy.md), exactly.
      The app asks for the camera and the microphone for voice rooms (#5845). What they see and hear
      is end-to-end encrypted between the people in the room and never reaches AutoButler, so it is
      not data collected.
- [ ] **Content rating questionnaire** (IARC).
- [ ] **Public privacy policy URL** — the canonical policy lives in [`docs/privacy-policy.md`](./privacy-policy.md)
      and in-app at `/privacy` (**Settings > About > Privacy Policy**); publish the public URL on
      `quark.autobutler.org` and enter it in Play Console before submission. Until
      `https://quark.autobutler.org/privacy` exists, use
      `https://github.com/autobutler-org/quark/blob/main/docs/privacy-policy.md`.
- [x] **A demo for the reviewer** — a reviewer has no Quark device. **Try demo** on the
      sign-in page opens the app on bundled samples with no network (JN-AUTH-026).
- [ ] Point the reviewer notes at **Try demo**; no URL or credentials are needed.
- [ ] **Closed testing requirement** — new developer accounts must run a closed test before
      production access is granted. This does not gate the internal track, but it can add
      weeks before public release.
- [ ] **Foreground service declaration for the microphone** — the text is under
      [Declaring the microphone foreground service](#declaring-the-microphone-foreground-service). Play asks for
      it with the first bundle that has `FOREGROUND_SERVICE_MICROPHONE`.
- [ ] Store listing: screenshots, feature graphic, short and full description, category.

### Declaring the microphone foreground service

Play Console asks about every foreground service type an app declares, under **Policy > App content > Foreground
service permissions**. Voice rooms (#5942) add the `microphone` type and a second use of `mediaPlayback`. Voice rooms
are off in the build unless `VOICE_ROOMS` is on, but the manifest declares the service either way, so the form has to
be filled in for the first bundle that carries it. The owner submits it.

**`FOREGROUND_SERVICE_MICROPHONE`**

- **Task:** choose the one for voice or video calls. If the form only offers **Other**, choose that and use the
  description below.
- **Description:**

  > Quark has voice rooms: a person opens a chat channel and taps the headphones button to talk with the other
  > members of that channel, as in a group call. The foreground service starts when they tap it, with the app on
  > screen, and sends their voice to the people in the room while they lock the phone or use another app. An ongoing
  > notification shows the channel, whether the microphone is on, and buttons to mute and to leave. The service ends
  > as soon as they leave the room, from the notification or in the app, or close the app from the recents list.
  > Nothing is recorded, and the sound is end-to-end encrypted.

- **What happens if the task is deferred or interrupted by the system:**

  > The person stops hearing the others and can no longer be heard, in the middle of a conversation. It can't be
  > started later, because the conversation is live.

- **Video:** a link to a short screen recording that shows opening a channel, joining its voice room, the
  notification, going to the home screen and locking the phone while the conversation goes on, muting from the
  notification, and leaving from it. Record it on a build made with `--dart-define=VOICE_ROOMS=true`.

**`FOREGROUND_SERVICE_MEDIA_PLAYBACK`** is already declared for music. Add this to its description:

> Someone who joins a voice room only to listen, without allowing the microphone, hears it through the same type of
> service, with the same notification.

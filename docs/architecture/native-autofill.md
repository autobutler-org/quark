# Native password autofill on iOS and Android

How Quark's mobile apps fill (and on Android, save) logins from each account's end-to-end encrypted vault
through the operating system's native password autofill (#3592, #3594, #3595–#3602), without changing any
server vault or login API contract.

## Architecture at a glance

Native autofill splits the work between the Flutter app (which talks to the Quark server and manages the
encrypted vault) and thin native platform components (which answer OS autofill requests offline without
booting a Flutter engine or running Argon2id).

```mermaid
flowchart TB
    subgraph Server["Quark server (ciphertext only)"]
        api["GET / POST /api/v0/vault/items"]
    end

    subgraph Flutter["Quark Flutter app (Dart + libsodium)"]
        vc["VaultController<br/>(password + biometric unlock)"]
        vac["VaultAutofillController<br/>(ciphertext cache sync)"]
        vqt["VaultAutofillQuickTypeController<br/>(iOS opt-in QuickType)"]
        vsc["VaultAutofillSaveController<br/>(Android save upload)"]
    end

    subgraph Storage["Device-local protected storage"]
        ks[("Platform biometric keystore<br/>iOS Keychain (.biometryCurrentSet)<br/>Android Keystore AES-256-GCM + VaultKeyFile")]
        cache[("Shared encrypted ciphertext cache<br/>vault-autofill/&lt;accountKey&gt;.json<br/>iOS App Group / Android noBackupFilesDir")]
        quicktypeStore[("iOS ASCredentialIdentityStore<br/>(opt-in, off by default:<br/>domains + usernames only)")]
    end

    subgraph NativeIOS["iOS AutoFill Extension (Swift, pure UIKit)"]
        iosExt["CredentialProviderViewController<br/>+ CredentialVaultSession"]
        iosReader["ios/Shared/VaultAutofillReader.swift<br/>(HChaCha20 + CryptoKit.ChaChaPoly + BLAKE2b)"]
    end

    subgraph NativeAndroid["Android AutofillService (Kotlin, API 26+)"]
        andSvc["QuarkAutofillService<br/>(browser + APK cert verification)"]
        andUnlock["AutofillUnlockActivity<br/>(FLAG_SECURE, BiometricPrompt)"]
        andSave["AutofillSaveActivity +<br/>VaultAutofillSaveStore (in-memory CharArray)"]
        andReader["org.autobutler.vault.*<br/>(HChaCha20 + javax.crypto ChaCha20-Poly1305 + BLAKE2b)"]
    end

    api <-->|"ciphertext only"| vc
    api -->|"GET ciphertext (no biometrics)"| vac
    api <-- "POST new encrypted item" --- vsc

    vc <-->|"org.autobutler/vault_keystore"| ks
    vac -->|"atomic write / wipe"| cache
    vqt -->|"org.autobutler/vault_autofill_quicktype"| quicktypeStore

    iosExt --> iosReader
    iosReader -->|"per-fill Face ID / Touch ID"| ks
    iosReader -->|"read offline"| cache

    andSvc -->|"fill: immutable PendingIntent"| andUnlock
    andUnlock --> andReader
    andReader -->|"per-use BIOMETRIC_STRONG CryptoObject"| ks
    andReader -->|"read offline"| cache

    andSvc -->|"save: opaque saveId only"| andSave
    andSave -->|"org.autobutler/vault_autofill_save<br/>(live or headless engine)"| vsc
    vsc -->|"refresh cache"| vac
```

## Core design decisions

Early design work (#3594 / #3706) weighed four foundational choices. What shipped in #3595–#3602 keeps those
security goals while avoiding third-party native crypto libraries and keeping both builds FOSS-clean:

### 1. Native platform crypto, zero third-party dependencies, no Flutter engine on fill

- **Why not a Flutter engine on fill:** An iOS AutoFill Credential Provider extension runs under a strict OS
  memory cap, and Argon2id key derivation (`KdfParams.standard`: 3 passes, 64 MiB) plus a Flutter engine would
  risk extension termination and slow down every login fill.
- **Why not `swift-sodium` / `lazysodium-android`:** Earlier prototypes hit CocoaPods/SPM signing complexity,
  Gradle lockfile/FOSS constraints, and native CI toolchain mismatches. Because autofill fill never runs
  Argon2id (unlocking from scratch happens in the Quark app), native code needs only XChaCha20-Poly1305 and
  keyed BLAKE2b-128.
- **What shipped (#3597):** Both native readers implement 20-round HChaCha20 subkey derivation (per
  `draft-irtf-cfrg-xchacha`) over platform IETF ChaCha20-Poly1305 — `CryptoKit.ChaChaPoly` on iOS 13+ and
  `javax.crypto.Cipher("ChaCha20-Poly1305")` on Android API 28+ — plus compact RFC 7693 keyed BLAKE2b-128 for
  vault key fingerprints. Zero third-party Swift, CocoaPods, or Maven/Gradle dependencies were added.
- **Android save exception (#3602):** Saving a brand-new login must verify the live vault, encrypt a new
  Plaintext Layout 1 item, upload it with `POST /api/v0/vault/items` using the signed-in session, and refresh
  the shared cache. Instead of copying session tokens into native code or maintaining an offline outbox,
  `VaultAutofillSaveBridge` hands the confirmed save to the live Flutter engine or starts a short-lived
  headless Flutter engine (`vaultAutofillSaveBackgroundMain`) when Quark is closed, then tears it down.
- **Memory measurement status:** The iOS extension uses pure UIKit (`UITableView` + `UISearchBar`) and
  decrypts a chosen entry's password on demand inside an `autoreleasepool` block so plaintext passwords never
  sit across the list. Peak dirty memory in Instruments (empty list and 1,000-item vault fill) has **not yet
  been measured on a physical iOS device** (blocked on #3662 and Xcode target wiring; see
  [What is not done yet](#what-is-not-done-yet)).

### 2. Opt-in biometric keystore cache (per-use, biometrics only)

Opt-in per device (#3595): the app offers a calm banner after password unlock or vault setup, and a toggle in
the Vault **More** / **Export** menu lets the user turn it on or off at any time.

- **Opaque account key:** Both platforms key cached entries by
  `acct_<hex(sha256(normalizedHost + "\0" + username))>` (`vaultBiometricAccountKey` in
  `lib/services/vault_biometric_keystore.dart`), so neither Quark server addresses nor usernames appear in
  Keychain account attributes or filenames.
- **Non-secret 16-byte key fingerprint:** `AccountCrypto.vaultKeyFingerprint` computes keyed BLAKE2b-128 over
  `"quark-vault-key-fingerprint-v1"` keyed with the 32-byte vault key. It is stored beside the wrapped key and
  in the ciphertext cache so the app and native providers can check whether a key exists and detect a replaced
  vault without triggering a biometric prompt.
- **iOS (`ios/Runner/VaultKeystoreChannel.swift`, `ios/Shared/VaultAutofillReader.swift`):** Stores the
  32-byte vault key as a Keychain generic-password item (`service = "org.autobutler.quark.vault"`, fingerprint
  in `kSecAttrGeneric`) with `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` and `.biometryCurrentSet`.
  Device passcode fallback is explicitly disabled (`localizedFallbackTitle = ""`), items never sync to iCloud
  Keychain or device backups, adding or removing a Face ID / Touch ID enrollment invalidates the item (also
  tracked via a SHA-256 hash of `LAContext.evaluatedPolicyDomainState` in `UserDefaults`), and a `UserDefaults`
  install marker wipes leftover Keychain items on the first launch of a fresh install.
- **Android (`android/app/src/main/kotlin/org/autobutler/VaultKeystoreChannel.kt`, `VaultKeyFile.kt`):**
  Requires Android 10 (API 29+) and strong biometrics (`BIOMETRIC_STRONG`). Generates a hardware-backed
  AES-256-GCM key (`alias = "quark_vault_autofill_v1"`, StrongBox when available else TEE, rejecting
  software-only keystores) with `setUserAuthenticationRequired(true)`,
  `setInvalidatedByBiometricEnrollment(true)`, `setUnlockedDeviceRequired(true)`, and per-use authentication
  (`setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)` on API 30+, validity `-1` on API 29). The
  32-byte vault key is sealed with a `BiometricPrompt.CryptoObject` into a 77-byte binary file under
  `Context.noBackupFilesDir/vault-keystore/<accountKey>.bin`:
  - Byte `0`: format version (`1`)
  - Bytes `1..16`: 16-byte keyed BLAKE2b-128 fingerprint
  - Bytes `17..28`: 12-byte AES-256-GCM IV
  - Bytes `29..76`: 48-byte AES-256-GCM ciphertext (32-byte key + 16-byte tag)
  - AAD: `utf8("quark-vault-keystore-v1") || 0x00 || 0x01 || utf8(accountKey) || 0x00 || fingerprint`
    so files cannot be swapped across accounts or tampered with.
- **Lock, password change, and vault replacement semantics:**
  - Manual lock or the 15-minute idle lock in Quark clears the in-memory vault key while keeping the biometric
    keystore entry intact. The iOS extension also enforces a 15-minute idle lock while its sheet stays open.
  - Changing the Quark login password (JN-VT-020) re-wraps the same 32-byte vault key on the server, so the
    cached biometric key stays valid.
  - Replacing the vault via **Start over** (JN-VT-021) or deleting it from another device generates a new
    vault key. A fingerprint mismatch or failed item decryption deletes the stale cached key and ciphertext
    cache and asks the user to unlock once with their password in Quark.

### 3. Shared encrypted ciphertext cache (offline-first, zero server calls on fill)

Managed by `VaultAutofillController` (`lib/controllers/vault_autofill_controller.dart`) and
`VaultAutofillCache` (`lib/services/vault_autofill_cache*.dart`, #3596):

- **Schema 1 JSON (`vault-autofill/<accountKey>.json`):** Stores `schema` (`1`), normalized `host`,
  `username`, base64 `keyFingerprint`, UTC `syncedAt`, and `items` (exact `id`, `ciphertext`, `nonce`, and
  `formatVersion` returned by `GET /api/v0/vault/items`). Never stores plaintext entries, passwords, session
  tokens, `wrappedByPassword`, or `kdfParams`.
- **Storage locations:**
  - **iOS:** App Group `group.org.autobutler.quark` at
    `Library/Application Support/vault-autofill/<accountKey>.json`, written atomically via `.tmp` + rename
    with `FileProtectionType.completeUntilFirstUserAuthentication` and excluded from backups. Returns `nil`
    gracefully until #3662 + Xcode wiring attaches `Runner.entitlements`.
  - **Android:** `Context.noBackupFilesDir/vault-autofill/<accountKey>.json`, written atomically. Only the
    active account's snapshot file is kept (`write` removes other account snapshots while preserving Android's
    non-secret sidecar files `pending-app-links.json` and `assetlinks-cache.json`).
  - **Web and desktop:** No-op stub.
- **Refresh and staleness:** Refreshes on startup, unlock, local edits, and `vault_changed` / `resync` events
  even while the vault is locked, without prompting for biometrics. Transient offline errors retain the last
  snapshot so autofill works offline. Snapshots older than 7 days (`VaultAutofillCache.staleAfter`) display a
  footer: `"Last updated <date>. Open Quark to refresh."`
- **Revocation and cleanup:** Sign-out, account or Quark switch, host removal, account deletion, vault
  start-over or deletion, `401 Unauthorized`, biometric invalidation, or turning biometric unlock off wipes
  the cached keystore key, the ciphertext cache, Android's pending/DAL sidecars, and iOS QuickType identities
  (with generation guards so an in-flight fetch cannot write stale data back).

### 4. Platform floors and identifiers

- **iOS:** Deployment target stays `15.0`. `CredentialProviderViewController` implements both iOS 15–16
  (`ASPasswordCredentialIdentity`) and iOS 17+ (`ASCredentialRequest`) entry points.
- **Android:** App `minSdk = 24`. `QuarkAutofillService` is disabled on API 24–25 and enabled on API 26+ via
  `@bool/quark_autofill_enabled` (`res/values/bools.xml` vs `res/values-v26/bools.xml`). Biometric vault
  unlock and autofill decryption require Android 10 (API 29+) with hardware-backed `BIOMETRIC_STRONG`.

| Component or identifier | Value |
| --- | --- |
| iOS containing app bundle ID | `org.autobutler.quark` |
| iOS extension bundle ID | `org.autobutler.quark.CredentialProvider` |
| iOS App Group | `group.org.autobutler.quark` |
| iOS Keychain service | `org.autobutler.quark.vault` |
| iOS `Runner` Keychain access groups | `$(AppIdentifierPrefix)org.autobutler.quark` (first, private to `Runner`), `$(AppIdentifierPrefix)org.autobutler.quark.shared` (second) |
| iOS `CredentialProvider` Keychain access group | `$(AppIdentifierPrefix)org.autobutler.quark.shared` only |
| iOS deep link into Vault | `quark://app/vault` |
| Android package / application ID | `org.autobutler.quark` |
| Android Keystore AES-256-GCM alias | `quark_vault_autofill_v1` |
| Android autofill components | `QuarkAutofillService`, `AutofillUnlockActivity`, `AutofillSaveActivity` (under `org.autobutler.vault`) |
| Flutter MethodChannels | `org.autobutler/vault_keystore`, `org.autobutler/vault_autofill_settings`, `org.autobutler/vault_autofill_app_links`, `org.autobutler/vault_autofill_save`, `org.autobutler/vault_autofill_quicktype` |

## Native readers and shared test vectors

To prevent cryptographic or parsing drift between Dart (`lib/services/account_crypto.dart`), Swift
(`ios/Shared/VaultAutofillReader.swift`), and Kotlin (`android/app/src/main/kotlin/org/autobutler/vault/`),
all three share one fixture file: `test/testdata/vault_autofill_vectors.json` (#3597). It pins:

- **Key wrap and item AEAD:** `XChaCha20-Poly1305` with item additional data
  `utf8("quark-vault-item-v1") || 0x00 || formatVersion` (`formatVersion = 1`), shared with
  `quark-browser-extensions` and `test/services/account_crypto_test.dart`, plus negative cases (wrong key,
  unsupported `formatVersion` 0 and 2, flipped ciphertext/tag bits, 23- and 25-byte nonces, truncated and
  empty ciphertexts).
- **HChaCha20 and keyed BLAKE2b-128:** Exact subkey and 16-byte `vaultKeyFingerprint` outputs.
- **Account key normalization:** `acct_<sha256(normalizedHost\0username)>`.
- **Snapshot decoding:** Full schema 1 `VaultAutofillCache` snapshots, including skipping unknown
  `formatVersion: 2` items, honoring `matchMode: "never"` and `"host"`, and rejecting fingerprint mismatches
  or malformed JSON.
- **Android `VaultKeyFile` v1:** The 77-byte binary layout and AES-256-GCM AAD bytes.
- **URL and item JSON parity:** 35-case `hostOf` URL normalization table, 13-case host/parent-domain matching
  table, and 16-case Plaintext Layout 1 JSON table.

`test/services/vault_autofill_vectors_test.dart` verifies every section against real Dart libsodium and runs
constant-parity checks across the Dart, Swift, and Kotlin sources. Both native readers wipe key and plaintext
buffers on every path and redact secrets from string representations.

## Platform flows

### iOS AutoFill extension and opt-in QuickType (#3598, #3599)

- **Credential Provider (`ios/CredentialProvider/`):**
  - `provideCredentialWithoutUserInteraction` always returns `.userInteractionRequired` so Face ID or Touch ID
    is verified on every fill before any credential is shown or returned.
  - `CredentialVaultSession` runs a single `LAContext` biometric check (no passcode fallback), unwraps the
    vault key, verifies its fingerprint against the App Group snapshot, decrypts password-free metadata
    (`CredentialListEntry`) for `CredentialListViewController`, and wipes the vault key immediately.
  - Selecting an entry decrypts only that entry's password on demand inside an `autoreleasepool` block and
    wipes key and plaintext buffers in `defer`.
  - When locked, unconfigured, invalidated by a biometric change, or stale, the extension fills nothing and
    offers **Open Quark** (`quark://app/vault`), falling back to Home Screen instructions if the OS disallows
    opening URLs from the extension context.
  - `Info.plist` sets `ProvidesPasswords = true` and `ProvidesPasskeys = false`.
- **Opt-in QuickType suggestions (`ios/Runner/VaultAutofillQuickTypeChannel.swift`,
  `lib/controllers/vault_autofill_quicktype_controller.dart`):**
  - Off by default. Controlled in Quark under **Settings › Apps and notifications › Password autofill › Show
    my logins above the keyboard**.
  - Plain-language UI explicitly states the privacy tradeoff: to show suggestions above the keyboard, iOS
    stores site addresses and usernames unencrypted in `ASCredentialIdentityStore`, while passwords remain
    locked behind Face ID or Touch ID.
  - Populates only `(domain, username, "<accountKey>:<itemId>")` when Quark is enabled as an iOS AutoFill
    provider, stripping URLs to host only and excluding folders, incomplete entries, and `matchMode: "never"`.
  - Re-syncs on unlock and vault changes, and calls `removeAllCredentialIdentities` on opt-out, sign-out,
    account/host switch, biometric disable or lockout, vault reset, `401`, or cache wipe.

### Android `AutofillService`: fill, native app matching, and save (#3600–#3602)

- **Filling logins (`QuarkAutofillService`, `AutofillUnlockActivity`, `VaultAutofillParser`, #3600):**
  - Never decrypts vault items during `onFillRequest` and never fills Quark's own package.
  - Parses only visible, focusable, enabled username and password fields (failing closed on cross-origin
    `webDomain` mismatches) and returns an immutable-`PendingIntent` dataset (`Unlock Quark`) when biometric
    unlock and a non-empty snapshot are ready, or an `Open Quark` dataset that fills nothing otherwise.
  - `AutofillUnlockActivity` is non-exported and sets `FLAG_SECURE` (blocking screenshots and recent-app
    thumbnails). Before prompting `BiometricPrompt.CryptoObject`, it names the requesting app and verified
    site in plain words (`"Fill your <domain> login into <app>?"` or `"Fill a login into <app>?"`).
  - After decryption, it immediately wipes the 32-byte vault key and either returns a single match or opens a
    searchable password-free picker whose state clears on fill, cancel, or destroy.
- **Browser `webDomain` allowlist (`VaultAutofillBrowsers`, #3600):**
  - Trusts `AssistStructure.ViewNode.webDomain` only when the requesting package is in `ALLOWED_BROWSERS`
    (Google Chrome Stable/Beta, Mozilla Firefox Stable/Beta, Brave Stable/Beta, Samsung Internet Stable/Beta,
    Microsoft Edge, DuckDuckGo, Vivaldi) **and** its installed APK has a single active signing certificate
    matching the pinned release SHA-256 digest (declared in `<queries>` for Android 11+ package visibility).
    Any other package's `webDomain` is discarded.
- **Native Android app matching (`VaultAutofillAppMatcher`, `VaultAutofillDigitalAssetLinks`,
  `VaultAutofillAppLinksStore`, #3601):**
  - Never matches a native app on package name alone. Both `QuarkAutofillService` and `AutofillUnlockActivity`
    require a single verifiable APK signing certificate SHA-256 (`installedSingleSignerDigest`), failing
    closed on multi-signer or unreadable APKs.
  - Matches through three verified paths:
    1. **Stored links:** Optional `androidApps` array (`packageName`, `sha256CertFingerprints`, optional
       `label`) inside Plaintext Layout 1 JSON (`formatVersion` stays `1`; Dart edits preserve `androidApps`
       and `unknownFields`).
    2. **Direct HTTPS Digital Asset Links:** Intersects local `asset_statements` metadata and reverse-DNS
       package tokens against domains already in the user's decrypted vault, fetches
       `https://<domain>/.well-known/assetlinks.json` directly over HTTPS (redirects disabled, bounded size
       cap, **never calling Google's third-party Digital Asset Links API**), and caches results in
       `noBackupFilesDir/vault-autofill/assetlinks-cache.json`.
    3. **First-time linking:** If no login matches yet, the user can search their logins, pick one, and see
       `"Use this login for <app>?"` with **Use and remember** or **Just this once**. **Use and remember**
       records the verified `(packageName, sha256CertDigest, label)` in
       `noBackupFilesDir/vault-autofill/pending-app-links.json` (zero secrets) for immediate offline reuse and
       syncs it into the encrypted vault entry the next time Quark is unlocked. Users can remove a link from
       the entry details screen under **Linked Android apps › Unlink**.
- **Saving new logins (`VaultAutofillSaveParser`, `VaultAutofillSaveStore`, `AutofillSaveActivity`,
  `VaultAutofillSaveBridge`, `VaultAutofillSaveController`, #3602):**
  - `onFillRequest` attaches `SaveInfo` (required password field + optional username field) for verified web
    domains and verified single-signer native apps.
  - `onSaveRequest` extracts credentials across single-screen and two-step login `FillContext`s and places at
    most one pending entry in `VaultAutofillSaveStore` — an in-memory `CharArray` with a 2-minute TTL that
    never touches disk or `SharedPreferences` and overwrites password characters with `\u0000` on discard,
    replacement, expiry, or clear.
  - Only a random 16-byte `saveId` crosses the `Intent` into non-exported, `FLAG_SECURE`,
    `excludeFromRecents="true"` `AutofillSaveActivity`. The dialog shows `"Save this login to Quark?"`, the
    site or app name, and the username — never the password.
  - Confirming requires either per-use `BIOMETRIC_STRONG` `CryptoObject` unlock or Quark password unlock, then
    dispatches over `org.autobutler/vault_autofill_save` to the live Flutter engine or a short-lived headless
    engine (`vaultAutofillSaveBackgroundMain`), which verifies the vault key against existing server items
    (rejecting stale keys), encrypts via `AccountCrypto`, uploads via `POST /api/v0/vault/items`, and
    refreshes the shared ciphertext cache.

## Trust boundaries and threat model

| Trust boundary | What it protects | Honest limits |
| --- | --- | --- |
| **Quark server and backups** | Server stores only ciphertext (`vault_keys`, `vault_items`). Neither admins nor database backups see vault keys, passwords, URLs, usernames, passkeys, or `androidApps` links. | Server sees item count, ciphertext sizes, and timestamps. Rollback/omission detection is proposed in [vault-rollback-detection.md](../design/vault-rollback-detection.md) and not yet implemented. |
| **Device disk and cloud backups** | Wrapped keys and ciphertext caches stay out of iCloud Keychain, iOS backups (`ThisDeviceOnly` + backup exclusion), and Android Auto Backup (`noBackupFilesDir`). Android Keystore AAD binds each wrapped key to its account and fingerprint. | If an iOS user explicitly opts into **Show my logins above the keyboard**, iOS stores site domains and usernames unencrypted in `ASCredentialIdentityStore` (passwords still stay encrypted behind biometrics). Android `assetlinks-cache.json` and `pending-app-links.json` hold non-secret domain/package/cert metadata and are wiped on sign-out. |
| **Locked or stolen phone (even with shoulder-surfed passcode)** | `.biometryCurrentSet` (iOS) and `BIOMETRIC_STRONG` hardware-backed StrongBox/TEE with `setInvalidatedByBiometricEnrollment(true)` (Android) require a real biometric check per use, refuse device passcode fallback, and invalidate on enrollment changes. | Users without enrolled strong biometrics cannot use autofill fill and continue unlocking the vault with their password in Quark. |
| **iOS process and Keychain isolation** | `Runner.entitlements` keeps `$(AppIdentifierPrefix)org.autobutler.quark` first so `flutter_secure_storage` session tokens and chat identity seeds remain unreachable by `CredentialProvider`, which has only `$(AppIdentifierPrefix)org.autobutler.quark.shared`. Extension has no network access. | Until `Runner.entitlements` and `kSecAttrAccessGroup` are wired in Xcode (#3662), `Runner` writes to its default group and the extension target is not yet embedded in shipped builds. |
| **Malicious or look-alike Android apps** | `webDomain` is ignored outside certificate-pinned browsers; native apps require single-signer APK SHA-256 verification; unlock/save dialogs are non-exported and `FLAG_SECURE`; passwords never enter an `Intent` or disk; invisible/disabled fields are skipped. | If a user explicitly chooses **Use and remember** or **Just this once** for a malicious app they mistook for a real one, Quark will fill what they confirmed. |
| **Remote revocation and compromised OS** | Sign-out, vault reset, or `401` immediately wipes local autofill state when Quark runs. | Because fill works offline, signing a phone out from another device stops autofill only when Quark next connects to the server. A rooted Android device or jailbroken iPhone with code execution inside Quark's process can read decrypted credentials in memory while unlocked; Quark does not add Google Play Integrity (would break Android FOSS / zero Google Play Services). |

## What is not done yet

All Dart, Swift, and Kotlin implementation slices (#3595–#3602) are merged on `main`, and Dart unit, widget,
and security/manifest contract tests plus Android Gradle compilation run in CI. The following items are
**not finished yet** and must be completed before claiming native autofill is verified end-to-end in shipped
releases:

1. **iOS Apple Developer Portal and Xcode target wiring (#3662, `ios/CredentialProvider/README.md`):**
   `ios/Runner.xcodeproj/project.pbxproj` is intentionally unchanged so CI `build-ios` stays green until
   someone with Apple Developer access to team `4NK7MWUA57` completes:
   - Register App Group `group.org.autobutler.quark`.
   - Enable **App Groups** (`group.org.autobutler.quark`) and **AutoFill Credential Provider** on App ID
     `org.autobutler.quark`, regenerate its App Store provisioning profile, and update
     `IOS_PROVISIONING_PROFILE_BASE64`.
   - Register App ID `org.autobutler.quark.CredentialProvider` with **AutoFill Credential Provider** and
     **App Groups** (`group.org.autobutler.quark`), create its App Store profile, and store it as a second CI
     secret (for example `IOS_CREDENTIAL_PROVIDER_PROVISIONING_PROFILE_BASE64`).
   - In Xcode (`ios/Runner.xcworkspace`): assign `ios/Runner/Runner.entitlements` to `Runner`, add
     `AppIdentifierPrefix = $(AppIdentifierPrefix)` to `ios/Runner/Info.plist`, pass `kSecAttrAccessGroup`
     (`"<AppIdentifierPrefix>org.autobutler.quark.shared"`) in `ios/Runner/VaultKeystoreChannel.swift`, add
     `ios/Runner/VaultAutofillQuickTypeChannel.swift` to `Runner`'s Compile Sources, and create the
     `CredentialProvider` AutoFill extension target with all files in `ios/CredentialProvider/` plus
     `ios/Shared/VaultAutofillReader.swift`.
   - Update `scripts/ios-ci-signing.bash`, `.github/workflows/build.yml`, `.github/workflows/release-ios.yml`,
     and `docs/ios-release.md` to install both profiles and map both bundle IDs in `ExportOptions.ci.plist`.
2. **Physical iOS device verification and Instruments memory measurement:**
   - Enable Quark in iOS Settings, verify Face ID / Touch ID unlock and AutoFill in Safari and another app,
     and verify opt-in QuickType suggestions above the keyboard and immediate clearing on opt-out/sign-out.
   - Measure peak dirty memory of `CredentialProvider.appex` in Xcode **Instruments** (Allocations + VM
     Tracker) for an empty list and for a fill from a 1,000-item vault, and record the measured numbers here.
3. **Physical Android device verification (API 29+ strong biometrics, API 26–28, and API 24–25):**
   - Settings chooser flow (**Settings › Apps and notifications › Password autofill › Autofill passwords**).
   - Browser fill across installed Chrome and other allowlisted browsers (verifying release signing
     certificates, anti-phishing prompt, StrongBox/TEE `BiometricPrompt`, single and multi-match fill).
   - Native Android app matching via live `/.well-known/assetlinks.json`, first-time linking (**Use and
     remember** vs **Just this once**), unlinking on `VaultEntryPage`, and rejecting a look-alike APK signed
     with a different certificate.
   - Saving brand-new logins while Quark is open and while Quark is completely closed (exercising
     `vaultAutofillSaveBackgroundMain`), two-step login forms, and password fallback after biometric
     enrollment changes.
   - Installing on API 24–25 to confirm the app runs normally with `QuarkAutofillService` disabled.
4. **Known follow-ups (out of scope for #3592):**
   - Native mobile passkeys (iOS `ProvidesPasskeys = false`; Android Credential Manager
     `CredentialProviderService`).
   - Updating an existing vault entry's password from Android autofill (only saving a new login is built).
   - Saving new logins from the iOS AutoFill extension.
   - Native XCTest and Android JUnit runners executing `test/testdata/vault_autofill_vectors.json` directly in
     CI (currently pinned by Dart libsodium tests, static constant-parity guards, and Android Gradle
     compilation).
   - Vault rollback/manifest verification in native autofill ([vault-rollback-detection.md](../design/vault-rollback-detection.md)).
   - Preserving `androidApps` and unknown fields when editing vault entries in
     `autobutler-org/quark-browser-extensions`.

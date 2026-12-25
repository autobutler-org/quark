# iOS AutoFill Credential Provider Extension

Sources, configuration, and entitlements for Quark's iOS AutoFill Credential
Provider extension (`org.autobutler.quark.CredentialProvider`, #3598).

## Architecture

- **Zero duplicated crypto and zero third-party dependencies.** Decryption
  (XChaCha20-Poly1305), keyed BLAKE2b-128 fingerprints, BLAKE2b-256 manifest
  MAC and sorted per-item digest verification, host matching, snapshot
  decoding, and Keychain vault-key + 65-byte head-pin access are shared from
  `ios/Shared/VaultAutofillReader.swift` (#3597, #5486).
- **No Argon2id and no network calls.** Per the autofill design (#3633), the
  extension never derives keys from the vault password and never contacts the
  Quark server. When the cached vault key is missing, invalidated, or stale,
  the extension fills nothing and guides the user to open Quark (`quark://app/vault`)
  to unlock with their vault password.
- **Per-fill biometric verification.** `provideCredentialWithoutUserInteraction`
  always returns `.userInteractionRequired` so Face ID or Touch ID is verified
  before any credential is shown or returned.
- **Minimal memory footprint.** Pure UIKit (`UITableView` + `UISearchBar`), no
  Flutter engine, and on-demand single-item password decryption inside
  `autoreleasepool` blocks so plaintext passwords never sit across the list.
- **QuickType-ready (#3599).** `CredentialIdentityStoreHelper.swift` defines
  the `recordIdentifier` format and `ASCredentialIdentityStore` boundary, while
  intentionally leaving QuickType population off until #3599 adds the opt-in
  setting.

## Files

| File | Purpose |
| --- | --- |
| `CredentialProviderConfig.swift` | Shared constants, dynamic `<TeamID>.org.autobutler.quark.shared` access-group lookup, and plain-language user copy |
| `CredentialSearch.swift` | Password-free list entry model and plain-words multi-token search and ranking |
| `CredentialIdentityStoreHelper.swift` | `recordIdentifier` parser and `ASCredentialIdentityStore` boundary reserved for #3599 |
| `CredentialVaultSession.swift` | Biometric `LAContext` lifecycle, App Group cache inspection, and on-demand decryption via `ios/Shared/VaultAutofillReader.swift` |
| `CredentialListViewController.swift` | Pure UIKit credential list with plain-words search, Dynamic Type, no-match banner, and stale-cache footer |
| `CredentialProviderViewController.swift` | `ASCredentialProviderViewController` entry point (iOS 15+ and iOS 17+ `ASCredentialRequest` overloads) |
| `Info.plist` | Extension capabilities (`ProvidesPasswords = true`, `ProvidesPasskeys = false`), `NSFaceIDUsageDescription`, `AppIdentifierPrefix` |
| `CredentialProvider.entitlements` | AutoFill entitlement, App Group `group.org.autobutler.quark`, shared Keychain group `$(AppIdentifierPrefix)org.autobutler.quark.shared` |
| `CredentialProvider.xcconfig` | Includes `../Flutter/Generated.xcconfig` so version/build numbers match `Runner` |
| `PrivacyInfo.xcprivacy` | Privacy manifest (zero tracking, file timestamp reason `C617.1`) |
| `../Runner/Runner.entitlements` | Matching App Group and Keychain access groups for `Runner` (keeps `org.autobutler.quark` first so session tokens and chat seeds stay isolated from the extension) |

## Xcode Setup Steps (Owner)

`ios/Runner.xcodeproj/project.pbxproj` is intentionally unchanged in this PR so
the CI `build-ios` job stays green until Apple Developer Portal setup (#3662)
completes and the project can be wired in Xcode.

### 1. Apple Developer Portal (#3662)

1. Register App Group `group.org.autobutler.quark` under team `4NK7MWUA57`.
2. Enable **App Groups** (`group.org.autobutler.quark`) on App ID
   `org.autobutler.quark`, regenerate its manually managed App Store profile,
   and update the `IOS_PROVISIONING_PROFILE_BASE64` GitHub Actions secret.
3. Register App ID `org.autobutler.quark.CredentialProvider` with
   **AutoFill Credential Provider** and **App Groups**
   (`group.org.autobutler.quark`) enabled, create a manually managed App Store
   profile for it, and store it as a second GitHub Actions secret (for example
   `IOS_CREDENTIAL_PROVIDER_PROVISIONING_PROFILE_BASE64`).

### 2. Wire `Runner` in Xcode

1. Open `ios/Runner.xcworkspace` in Xcode.
2. Add `ios/Runner/Runner.entitlements` to the `Runner` group and set
   `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` for `Debug`,
   `Profile`, and `Release` on the `Runner` target.
3. Add `AppIdentifierPrefix = $(AppIdentifierPrefix)` to `ios/Runner/Info.plist`.
   `ios/Runner/VaultKeystoreChannel.swift` automatically resolves
   `"<AppIdentifierPrefix>org.autobutler.quark.shared"` when that key is set so
   biometric vault keys and 65-byte head pins (`org.autobutler.quark.vault_head`)
   are stored in the shared access group (leaving `flutter_secure_storage` items
   in `Runner`'s private first group).

### 3. Add the `CredentialProvider` Target in Xcode

1. Choose **File > New > Target > AutoFill Credential Provider Extension**:
   - **Product Name:** `CredentialProvider`
   - **Team:** `4NK7MWUA57` (Autobutler LLC)
   - **Bundle Identifier:** `org.autobutler.quark.CredentialProvider`
   - **Language:** Swift
   - **Embed in Application:** `Runner`
2. Delete the template `CredentialProviderViewController.swift`,
   `MainInterface.storyboard`, and generated `Info.plist` that Xcode creates.
3. Add all files in `ios/CredentialProvider/` (Swift sources, `Info.plist`,
   `CredentialProvider.entitlements`, `CredentialProvider.xcconfig`,
   `PrivacyInfo.xcprivacy`) to the `CredentialProvider` target (without copying).
4. Add `ios/Shared/VaultAutofillReader.swift` to the `CredentialProvider`
   target's **Compile Sources** build phase.
5. Configure the `CredentialProvider` target's build settings across `Debug`,
   `Profile`, and `Release`:
   - **Base Configuration:** `CredentialProvider/CredentialProvider.xcconfig`
   - **iOS Deployment Target:** `15.0`
   - **Info.plist File:** `CredentialProvider/Info.plist`
   - **Code Sign Entitlements:** `CredentialProvider/CredentialProvider.entitlements`
   - **Swift Language Version:** `5.0`
   - **Targeted Device Family:** `1,2` (iPhone and iPad, matching `Runner`)
   - **Frameworks:** `AuthenticationServices.framework`, `CryptoKit.framework`,
     `LocalAuthentication.framework`, `Security.framework` (auto-linked via
     modules; no CocoaPods or Flutter frameworks).
6. Confirm `Runner`'s **Embed Foundation Extensions** build phase embeds
   `CredentialProvider.appex`.

### 4. CI Signing & On-Device Verification

1. Update `scripts/ios-ci-signing.bash`, `.github/workflows/build.yml`,
   `.github/workflows/release-ios.yml`, and `docs/ios-release.md` to install
   both App Store provisioning profiles and map both bundle IDs
   (`org.autobutler.quark` and `org.autobutler.quark.CredentialProvider`) in
   `ExportOptions.ci.plist` and target-scoped build settings.
2. Run `make build/frontend/ios/ipa` and verify both `Runner.app` and
   `PlugIns/CredentialProvider.appex` are signed and bundled.
3. On a physical iOS device, turn Quark on in:
   - iOS 18 and later: **Settings > General > AutoFill & Passwords**
   - iOS 17 and earlier: **Settings > Passwords > Password Options**
4. Measure peak dirty memory in **Instruments** (Allocations + VM Tracker) for
   an empty list and for a fill from a 1,000-item vault, and record the numbers
   per #3598 and #3633.

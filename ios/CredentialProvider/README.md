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

## How it is built

`CredentialProvider` is a target of `ios/Runner.xcodeproj` (`org.autobutler.quark.CredentialProvider`), and
`ios/Runner/VaultAutofillQuickTypeChannel.swift` is compiled directly into `Runner` and registered in
`ios/Runner/AppDelegate.swift` (#6029). `test/ios_project_test.dart` verifies both targets' sources and settings.

- **Entitlements:** `Runner` is signed with `Runner/Runner.entitlements` (including App Group
  `group.org.autobutler.quark`, `com.apple.developer.authentication-services.autofill-credential-provider`, and
  `$(AppIdentifierPrefix)org.autobutler.quark.shared` after `Runner`'s private group), and `CredentialProvider` is
  configured with `CredentialProvider/CredentialProvider.entitlements`.
- **Version:** `CredentialProvider.xcconfig` includes `../Flutter/Generated.xcconfig` so its marketing version and
  build number match `Runner`.
- **App Store profile & embedding (#3662):** Embedding `CredentialProvider.appex` inside `Runner.app`'s
  **Embed Foundation Extensions** phase and CI signing in `scripts/ios-ci-signing.bash` await the manually managed App
  Store provisioning profile for `org.autobutler.quark.CredentialProvider` (#3662). Until `PlugIns/CredentialProvider.appex`
  is bundled in `Runner.app`, `VaultAutofillQuickTypeChannel` reports `isExtensionAvailable = false` so the iOS
  QuickType Settings switch stays hidden rather than pointing users at an absent AutoFill & Passwords entry.

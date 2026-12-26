<!-- cspell:words apns appex -->

# iOS Notification Service Extension

Sources, configuration, and entitlements for Quark's Signal-style zero-knowledge
iOS `NotificationServiceExtension` (`org.autobutler.quark.NotificationServiceExtension`, #5526).

## Architecture

- **Zero-knowledge APNs wake pings.** `cmd/push-relay` sends an identical static
  `mutable-content: 1` payload (`"Quark — New activity"`). Neither Apple nor the
  relay ever sees message content, senders, channels, or Quark hostnames.
- **Strict credential isolation.** The extension holds only the narrow per-device
  `wakeToken` stored in `$(AppIdentifierPrefix)org.autobutler.quark.push`, which
  is accepted solely by `GET /api/v0/push/wake-summary`. It cannot read
  `Runner`'s session tokens or chat seeds (`org.autobutler.quark`) nor
  `CredentialProvider`'s vault key (`org.autobutler.quark.shared`).
- **Pinned LAN TLS.** `WakeFetchClient` accepts system-trusted TLS certificates
  or a self-signed LAN certificate whose leaf DER SHA-256 matches the pinned
  fingerprint recorded when connecting to the Quark.
- **Clean fallback.** When the Quark is unreachable (e.g. away from home LAN) or
  extension time expires, iOS delivers the generic `"Quark — New activity"`
  alert without crashing or hanging.

## Xcode Setup Steps (Owner)

Following the same convention as `ios/CredentialProvider/README.md`,
`ios/Runner.xcodeproj/project.pbxproj` is intentionally unchanged in this PR so
the CI `build-ios` job stays green until Apple Developer Portal setup completes
and the provisioning profiles are added to CI secrets.

### 1. Apple Developer Portal

1. Enable **Push Notifications** on App ID `org.autobutler.quark`, regenerate
   its manually managed App Store profile, and update
   `IOS_PROVISIONING_PROFILE_BASE64`.
2. Generate an **APNs Auth Key (`.p8`)** under team `4NK7MWUA57` and deploy
   `cmd/push-relay` with `APNS_KEY_B64`, `APNS_KEY_ID`, `APNS_TEAM_ID`, and
   `APNS_BUNDLE_ID=org.autobutler.quark`.
3. Register App ID `org.autobutler.quark.NotificationServiceExtension`, create a
   manually managed App Store profile for it, and add it to `scripts/ios-ci-signing.bash`.

### 2. Wire `Runner` and `NotificationServiceExtension` in Xcode

1. Add `AppIdentifierPrefix = $(AppIdentifierPrefix)` to `ios/Runner/Info.plist`
   and wire `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` on `Runner`
   (alongside `#3662`).
2. Choose **File > New > Target > Notification Service Extension**:
   - **Product Name:** `NotificationServiceExtension`
   - **Team:** `4NK7MWUA57` (Autobutler LLC)
   - **Bundle Identifier:** `org.autobutler.quark.NotificationServiceExtension`
   - **Language:** Swift
   - **Embed in Application:** `Runner`
3. Replace the template files with the files in `ios/NotificationServiceExtension/`
   (`NotificationService.swift`, `WakeFetchClient.swift`, `Info.plist`,
   `NotificationServiceExtension.entitlements`,
   `NotificationServiceExtension.xcconfig`, `PrivacyInfo.xcprivacy`).
4. Set **Base Configuration** to
   `NotificationServiceExtension/NotificationServiceExtension.xcconfig`,
   **iOS Deployment Target** to `15.0`, **Info.plist File** to
   `NotificationServiceExtension/Info.plist`, and **Code Sign Entitlements** to
   `NotificationServiceExtension/NotificationServiceExtension.entitlements`.
5. Confirm `Runner`'s **Embed Foundation Extensions** build phase embeds
   `NotificationServiceExtension.appex`.

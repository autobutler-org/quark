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
  is accepted solely by `GET /api/v1/push/wake-summary`. It cannot read
  `Runner`'s session tokens or chat seeds (`org.autobutler.quark`) nor
  `CredentialProvider`'s vault key (`org.autobutler.quark.shared`).
- **Pinned LAN TLS.** `WakeFetchClient` accepts system-trusted TLS certificates
  or a self-signed LAN certificate whose leaf DER SHA-256 matches the pinned
  fingerprint recorded when connecting to the Quark.
- **Clean fallback.** When the Quark is unreachable (e.g. away from home LAN) or
  extension time expires, iOS delivers the generic `"Quark — New activity"`
  alert without crashing or hanging.

## How it is built

The Mac app compiles these sources too, with entitlements of its own
([Push notifications](../../docs/architecture/push-notifications.md#on-a-mac)). The rest of this section is the iPhone's.

`NotificationServiceExtension` is a target of `ios/Runner.xcodeproj`. Runner depends on it and copies it into the app in
**Embed Foundation Extensions**, which has to stay above Flutter's **Thin Binary** phase or Xcode reports a dependency
cycle. `test/ios_project_test.dart` checks that and the settings below.

- **Entitlements:** Runner is signed with `Runner/Runner.entitlements` and the extension with its own. Both name the
  `org.autobutler.quark.push` keychain group, and both find its team prefix through `AppIdentifierPrefix` in their
  `Info.plist`.
- **Push environment:** the `APS_ENVIRONMENT` build setting is `development` in Debug and Profile and `production` in
  Release. `aps-environment` is signed with it, and `PushBridge` reads it to say whether a device token is a sandbox one.
- **Version:** `NotificationServiceExtension.xcconfig` takes the version and build number from Flutter, because the App
  Store refuses an extension whose numbers differ from the app's.
- **CI signing:** `scripts/ios-ci-signing.bash` installs a profile for each of the two and `make check/frontend/ios/ipa`
  fails when the IPA lacks the extension or its entitlements. [`docs/ios-release.md`](../../docs/ios-release.md) lists
  the secrets and the App ID capabilities.

The relay also needs an APNs key, which only it holds. See
[`docs/architecture/push-notifications.md`](../../docs/architecture/push-notifications.md).

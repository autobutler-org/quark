<!-- cspell:words apns healthz degoogled workmanager remotemessaging -->

# Push Notifications and Background Sync

Quark delivers phone and Mac notifications without leaking message content, senders, channels, or Quark hostnames to any cloud
service, and without adding Firebase or Google Play Services on Android (#1602).

## Platform Split

| Platform | Bell & Calendar Alerts (app closed) | Instant Chat Alerts (app closed) |
| --- | --- | --- |
| **Android** (zero Google / F-Droid clean) | Periodic 15-minute `WorkManager` background sync (`NotificationSyncWorker`) | Opt-in `remoteMessaging` foreground service holding `/api/v1/events` open |
| **iOS** | Periodic `BGAppRefreshTask` (`org.autobutler.quark.notifications-refresh`) | Signal-style zero-knowledge APNs wake-ping via `cmd/push-relay` + `NotificationServiceExtension` |
| **macOS**, from the App Store | Calendar alerts, kept by macOS itself | The iOS path, with the same relay and extension |
| **macOS**, the `.dmg` for testers | Calendar alerts, kept by macOS itself | None |

## Signal-Style Zero-Knowledge Wake Flow

```mermaid
sequenceDiagram
    participant Q as User's Quark (home)
    participant R as push-relay (stateless)
    participant A as Apple APNs
    participant E as NotificationServiceExtension (iPhone or Mac)

    Q->>R: POST /v1/wake {"token":"<hex>","sandbox":false}
    R->>A: HTTP/2 POST /3/device/<token> {"aps":{"alert":{"title":"Quark","body":"New activity"},"mutable-content":1}}
    A->>E: Wake extension with static alert
    E->>Q: GET /api/v1/push/wake-summary (Authorization: Wake <secret>, pinned TLS cert)
    Q-->>E: {"title":"Quark","body":"New message in #general","link":"quark://app/chat/1"}
    Note over E: If Quark is unreachable, shows fallback "New activity"
```

### Privacy and Security Boundaries

- **Stateless relay (`cmd/push-relay/`):** Holds no database, no user accounts, and no Quark hostnames. `POST /v1/wake`
  caps bodies at 1 KiB and rejects unknown JSON fields so message text, channels, senders, or account IDs can never be
  accepted. Every wake emits the exact same static `mutable-content: 1` payload. Device tokens and client IPs are never
  logged and are rate-limited only by SHA-256 digest.
- **Dead-token pruning:** When APNs replies `410 Unregistered` or `400 BadDeviceToken`, the relay returns `410 Gone` so
  Quark deletes the dead row from `push_tokens`.
- **Scoped wake secret:** `PUT /api/v1/push/tokens` mints a random per-device wake secret and stores only its SHA-256
  hash in `push_tokens.wake_token_hash`. `NotificationServiceExtension` receives only this wake secret — never the user's
  full session token, chat keys, or vault keys. `GET /api/v1/push/wake-summary` accepts only this wake secret, enforces
  `AppChat`, `chatDoNotDisturb`, `mutedChatChannels`, `mentionsOnlyChatChannels`, and `notificationQuietHours`, and returns only channel/DM display
  labels (never ciphertext). Signing out (`DELETE /api/v1/push/tokens/{deviceId}`) or deleting the account revokes the
  secret immediately.
- **Zero outbound traffic by default:** Quark never calls the push relay unless at least one iPhone or Mac has registered a
  push token. Operators can point `QUARK_PUSH_RELAY_URL` at their own relay or set `QUARK_PUSH_RELAY_URL=off` to disable
  outbound wakes completely.

### On a Mac

The Mac app has the iPhone app's bundle ID, so the same relay and APNs key serve it, and `macos/Runner.xcodeproj`
compiles the extension from `ios/NotificationServiceExtension/`. Two things differ (#5901):

- **An open Mac app is not sent a push.** It keeps running behind other windows, where it shows its own alert, so a push
  would be a second one. It opens `/api/v1/events` with its push device id in `pushDevice`, and the dispatcher leaves
  out a Mac while such a socket is open. A Mac that goes to sleep can miss a push until the Quark notices the socket is
  gone. An iPhone is always woken: iOS suspends an app without closing its socket.
- **Only the App Store build is signed for push.** macOS refuses to run code that claims `aps-environment` or a keychain
  group without a provisioning profile, so `scripts/macos-package.bash` adds both when it signs the `.pkg`. Every other
  package leaves the extension out. The app reads its own signature to know which it is (`macos/Runner/PushChannel.swift`).

## Deploying `cmd/push-relay`

Every Quark uses `https://quark.push.autobutler.org` unless `QUARK_PUSH_RELAY_URL` says otherwise. That relay is deployed
from [autobutler-org/iac](https://github.com/autobutler-org/iac), which builds it from a pinned Quark tag. A relay serves
one app, the one in `APNS_BUNDLE_ID`, so another app gets a relay and an address of its own.

To run one yourself, build the binary with `make build/push-relay` or the container image from `cmd/push-relay/Dockerfile`.

| Environment variable | Required | Description |
| --- | --- | --- |
| `APNS_KEY_PATH` or `APNS_KEY_B64` | Yes (one) | Apple Push Notifications `.p8` ECDSA P-256 private key (file path or standard base64) |
| `APNS_KEY_ID` | Yes | 10-character Apple Key ID |
| `APNS_TEAM_ID` | Yes | Apple Developer Team ID (`4NK7MWUA57` for official builds) |
| `APNS_BUNDLE_ID` | No | Target app bundle ID (default `org.autobutler.quark`) |
| `PORT` | No | Listen port (default `8080`) |
| `TRUST_PROXY_HEADERS` | No | Set `true` behind a reverse proxy to read `X-Forwarded-For` / `X-Real-IP` for IP rate limits |

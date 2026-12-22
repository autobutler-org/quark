# Privacy Policy and Household Security Disclosures

*Last updated: December 17, 2026*

Quark is a self-hosted personal cloud that runs on hardware in your home. This document describes what data Quark handles, what stays on your devices, every operating-system permission the Quark app declares, how household accounts and encryption work, and when optional network requests leave your home network.

## Plain-Language Summary

- **Your files stay on your Quark.** Every photo, document, calendar event, message, and password vault entry lives on the Quark device you control. AutoButler does not host, copy, or store household files in an AutoButler cloud.
- **Zero telemetry, analytics, or advertising SDKs.** Neither the Quark server nor the Quark app (iOS, Android, web, or desktop) collects usage analytics, crash telemetry, advertising identifiers, or cross-app tracking data.
- **Permissions are used only for the features you turn on.** Quark never runs hidden background tracking. Every mobile permission maps to an explicit feature you choose to use.
- **Optional external connections are under your control.** Features that talk to external hosts — such as Remote Access, map tiles, chat link previews, RSS/Atom feeds, or offline map downloads — only run when enabled or requested by you or your Quark's admin.

---

## 1. What Data AutoButler Collects

**None by default.** The Quark application and Quark server software include:

- No analytics or telemetry SDKs.
- No third-party advertising networks or tracking frameworks.
- No automatic crash-reporting uploads. On native apps (iOS, Android, and desktop), Quark keeps a local, redacted diagnostic log on your device (capped at about 1 MiB). Nothing leaves your device unless you open **Settings > About > View app logs** and explicitly save or copy it yourself.
- No AutoButler cloud database of your household accounts, files, photos, messages, or password vault.

If you visit an AutoButler website (such as `autobutler.org` or `quark.autobutler.org`), join a waitlist, or email `support@autobutler.org`, that communication is handled separately outside the self-hosted Quark software.

---

## 2. Where Your Data Lives

### On your Quark device

Your household's Quark stores your files, photos, videos, albums, calendar events, feeds, encrypted chat ciphertext, encrypted vault ciphertext, account credentials (stored as salted SHA-256 digests of client-derived auth keys, never raw passwords), and app preferences on drives attached to or built into that Quark.

### On your phone, computer, or browser

- **Preferences and saved Quarks:** Saved Quark addresses, theme, and local UI preferences are stored in platform preferences (`NSUserDefaults` on iOS, `SharedPreferences` on Android, local storage on web/desktop).
- **Credentials and keys:** On mobile and desktop apps, your active session token and unwrapped chat identity seeds are stored in the platform secure keystore (iOS Keychain / Android Keystore via `flutter_secure_storage`) while signed in, and cleared on sign-out. On the web, unwrapped chat keys are never persisted to disk and are dropped on reload. Password vault keys and decrypted vault entries live in memory only and lock automatically after 15 minutes idle, on manual lock, or at sign-out.
- **Local caches and certificate pins:** Thumbnail caches, offline kept albums, phone backup ledgers, and SHA-256 pins of self-signed local Quark TLS certificates are kept locally in app storage on your device.
- **Account deletion:** Any user can delete their own account in **Settings > Account > Account and data > Delete account** (leaving files and other accounts intact). An admin can wipe a Quark in **Quark admin > Maintenance > Reset this Quark**.

---

## 3. Operating System Permissions

The Quark mobile apps declare only the permissions needed for specific features. You can deny or revoke any optional permission in your device's system settings; only the dependent feature stops working.

| Permission | Platforms | Why Quark requests it | When it is used |
| --- | --- | --- | --- |
| **Photo Library & Media Location** (`NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription`; Android `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_VISUAL_USER_SELECTED`, `READ_EXTERNAL_STORAGE`, `ACCESS_MEDIA_LOCATION`) | iOS, Android | Read photos and videos to back them up to your Quark, honor partial/selected-photo grants, preserve photo GPS EXIF coordinates during backup, and save downloaded photos/videos back to your library. | Only when you enable **Phone backup**, pick photos to upload, free up backed-up photos, or download media from your Quark to your device. |
| **Camera** (`NSCameraUsageDescription`) | iOS | Take a photo directly when picking a file to upload to your Quark. | Only when you choose the camera inside an upload picker. |
| **Microphone / Audio Recording** (`NSMicrophoneUsageDescription`; Android `RECORD_AUDIO`) | iOS, Android | Record a voice memo and save it directly on your Quark. | Only while you actively record a voice memo from **Files > Record**. Nothing is recorded in the background. |
| **Local Network Discovery & Networking** (`NSLocalNetworkUsageDescription`, `NSBonjourServices` `_quark._tcp`; Android `INTERNET`, `ACCESS_NETWORK_STATE`) | iOS, Android | Discover Quark devices advertising `_quark._tcp` via mDNS on your home Wi-Fi, connect to your Quark over LAN or Remote Access, and check whether you are on Wi-Fi (for Wi-Fi-only phone backup). | When discovering Quarks on your home network and communicating with your saved Quark. |
| **Location When In Use** (`NSLocationWhenInUseUsageDescription`) | iOS | Required by iOS when accessing location metadata embedded in photos (EXIF GPS) for library backup and photo map features. Quark **never** tracks your live GPS location or reports where you are. | Only when reading location metadata embedded in your photos. |
| **Notifications & Exact Alarms** (`POST_NOTIFICATIONS`, `SCHEDULE_EXACT_ALARM`, `RECEIVE_BOOT_COMPLETED`) | Android | Display progress notifications during long background phone backups, show chat alerts while the app is open (they name the channel, never the message, and pass through no push service), deliver scheduled calendar event alerts and optional morning summaries on time, and restore scheduled local alerts after a phone reboot or app update. | Only when you enable chat alerts, calendar alerts, morning summaries, feed/backup notifications, or background phone backup. |
| **Background Sync & Media Playback** (iOS `UIBackgroundModes`: `audio`, `fetch`, `processing`, `BGTaskSchedulerPermittedIdentifiers`; Android `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `WAKE_LOCK`) | iOS, Android | Keep music playing with lock-screen controls when the app is in the background, and let **Phone backup** continue uploading photos while the app is closed (respecting your Wi-Fi-only and charging-only settings). | Only while playing audio in the Music player or when **Phone backup** is turned on. |

---

## 4. Household Security Disclosures

### What an admin vs. a member can see on a shared Quark

Quark is designed for a household sharing one device (see [Accounts and sharing](./guides/accounts-and-sharing.md)):

- **Files and Photos:** Each account has a private home folder (`users/<name>`) hidden from other members unless explicitly shared. Group folders (`groups/<Group>`) and `groups/everyone` are visible to their members. **Admins can browse every folder on the Quark** (including every member's home folder through **All files**), manage sharing permissions, manage accounts and groups, and reset the Quark.
- **Password Vault:** Isolated per account and end-to-end encrypted. **Admins cannot open or recover another account's Vault**; requests to another account's vault return not found.
- **Chat Channels and Direct Messages:** End-to-end encrypted. **Admins cannot read direct messages or private channels they are not a member of.** Admins can see the names and topics of private channels in the admin channel list (for household administration), and an admin who already has `read_messages` in a channel can regenerate a channel key for *future* messages if all other key holders are offline — this never opens earlier messages.
- **Anonymous Channels:** Hide member identities from regular members using per-channel pseudonyms and per-channel keys, **not** from the Quark server, admins, or channel managers holding `manage_members`, who can view the pseudonym-to-account mapping.

### End-to-end encrypted Chat and Vault: guarantees and limits

Full cryptographic specifications live in [Chat Security](./chat-security.md). In summary:

- **What is protected:** Chat messages, attachments, reactions, poll answers, and Vault entries are encrypted on your device using libsodium (`XChaCha20-Poly1305`) before leaving your device. Account identity keys (`X25519`/`Ed25519`) and Vault keys are wrapped using keys derived from your login password and 16-word recovery phrase via `Argon2id` and `HKDF-SHA256` split keys — your Quark never receives the wrapping keys. Someone with disk access, a backup, or database access reads only ciphertext.
- **Metadata visible to the Quark:** The Quark still observes chat metadata needed to deliver messages: who belongs to a channel or DM, channel names/topics, when messages are sent/edited/deleted, ciphertext sizes, reactions/poll timing, read markers, typing indicators, online presence (within shared non-anonymous channels), and which messages an account saved.
- **Threat-model limits:**
  - *Web app trust:* In a browser, the Quark server serves the web client code itself. Only the native iOS, Android, and desktop apps execute cryptography independently of the server.
  - *Public-key distribution:* The Quark distributes members' public keys; out-of-band key verification (safety numbers) is not implemented yet.
  - *Unlocked devices and prior copies:* On mobile/desktop, unwrapped chat seeds stay in the platform keystore while signed in. Removing a channel member rotates keys for future messages, but cannot revoke copies or screenshots a member already saved.
  - *No admin recovery for Vault or lost keys:* If you lose both your password and your recovery phrase, neither an admin nor AutoButler can decrypt your Vault or chat history.

### Optional Remote Access (Tailscale / Headscale and relay behavior)

Remote Access is **off by default** and must be enabled by a Quark admin:

- **How it connects:** Enabling Remote Access enrolls your Quark (`tailscaled`) and, when signed in at home, your native mobile/Linux apps (embedded userspace `tsnet` node) into a private household network coordinated by AutoButler's Headscale control server (`https://quark.ts.autobutler.org`, configurable via `QUARK_HEADSCALE_URL`) and provisioning endpoint (`https://quark.ts.autobutler.org/provision`).
- **Encryption and relays:** All traffic between your devices and your Quark is end-to-end encrypted with WireGuard. Devices connect directly peer-to-peer whenever network firewalls allow; when NAT traversal requires a relay, encrypted WireGuard packets pass through a DERP relay. **Neither the Headscale coordination server nor any relay can decrypt your traffic**, and no files or photos are stored on AutoButler servers.
- **What the coordination server sees:** Device enrollment metadata (household ID, node public keys, node hostnames, and connection/IP endpoints required to coordinate WireGuard peers). Signing out on a phone stops and forgets that device's pairing, and an admin can disable Remote Access for the whole household at any time.

### Local certificate pinning

On mobile and desktop apps, Quark pins the SHA-256 fingerprint of your Quark's self-signed HTTPS certificate per `host:port` on first connection. If a certificate changes unexpectedly (for example after a reset or an attempted network interception), the app refuses to connect until you explicitly choose **Forget certificate** in host settings.

---

## 5. Optional External Requests

Outside of talking to your own Quark, the app and server contact third-party or external hosts only in these specific cases:

- **Chat link previews (native apps only):** When you paste a URL into the chat composer on iOS, Android, or desktop, **your sending device** (never the Quark server and never recipients) performs a plain HTTP `GET` (no cookies, no credentials, no referrer, capped at 256 KiB HTML and a 5-second timeout) to extract `<title>`, Open Graph tags, and a small downscaled preview thumbnail (at most 96×96 PNG, 6 KiB), then encrypts the preview inside the message. You can dismiss the preview with **×** before sending. The web app never fetches link previews, and recipients never contact the linked site to display them.
- **Photo map tiles and offline map packs:** By default, the photo map draws tiles from your Quark's own offline map pack with **no external requests**. An admin can optionally download a regional offline map pack by region name (never using photo coordinates) from GitHub Releases (`https://github.com/autobutler-org/quark/releases/download/map-packs/catalog.json`). Each user can also optionally switch to OpenStreetMap's public tile servers (`https://tile.openstreetmap.org/{z}/{x}/{y}.png`, unless disallowed by the Quark admin) or to their own custom tile server URL.
- **Release notes and updates:** On Quark appliances, OS and Quark updates are managed by NixOS rather than an in-app updater. Tapping the app version or **"What's in this release"** opens the corresponding GitHub release page (`https://github.com/autobutler-org/quark/releases/tag/...`) in your browser.
- **Lensfun lens correction database:** Camera and lens correction profiles from the [lensfun](https://lensfun.github.io/) project (licensed under CC-BY-SA 3.0) are stored locally on the Quark device (`data/lensfun`) and matched offline against photo EXIF data. No runtime requests are sent to lensfun; tapping the attribution row in **Settings > About** opens `https://lensfun.github.io/` in your browser.
- **RSS/Atom Feeds and Followed Calendars:** When you explicitly subscribe to a web feed or follow an external iCalendar (`https://`) URL, your Quark fetches those user-chosen URLs on schedule. In Feeds, remote images in articles are blocked or proxied through your Quark so external servers do not receive your browser's IP directly.
- **Support and issue tracker links:** Tapping **Visit support page** (`https://quark.autobutler.org/support`) or **Report an issue** (GitHub) in **Settings > About** opens those pages in your device's browser.

---

## 6. Contact and Source Verification

Quark is open-source software — you can inspect every permission, network call, and cryptographic primitive directly in the repository:

- **Source code:** <https://github.com/autobutler-org/quark>
- **Privacy or security questions:** `support@autobutler.org`

# Privacy Policy and Household Security Disclosures

*Last updated: January 1, 2027*

Quark is a self-hosted personal cloud that runs on hardware in your home. This document describes what data Quark handles, what stays on your devices, every operating-system permission the Quark app declares, how household accounts and encryption work, and when optional network requests leave your home network.

## Plain-Language Summary

- **Your files stay on your Quark.** Every photo, document, calendar event, message, and password vault entry lives on the Quark device you control. AutoButler does not host, copy, or store household files in an AutoButler cloud.
- **Zero telemetry, analytics, or advertising SDKs.** Neither the Quark server nor the Quark app (iOS, Android, web, or desktop) collects usage analytics, crash telemetry, advertising identifiers, or cross-app tracking data.
- **Permissions are used only for the features you turn on.** Quark never runs hidden background tracking. Every mobile permission maps to an explicit feature you choose to use.
- **Optional external connections are under your control.** Features that talk to external hosts — such as device updates, Remote Access, map tiles, chat link previews, RSS/Atom feeds, Google Drive import, or offline map downloads — only run when enabled or requested by you or your Quark's admin. Automatic updates are off until an admin turns them on.

---

## 1. What Data AutoButler Collects

**None of your files, photos, messages, calendar or passwords.** They go to the Quark in your home, not to AutoButler,
and we can't see them. Two optional features do send AutoButler a few technical details:

- **Remote Access**, off until an admin turns it on, sends the device and connection details listed in section 4.
- **Chat alerts on iPhone and Mac** send the push token described in section 5. Android phones don't use this.

App stores count data as "collected" when it leaves your phone, even when it only goes to your own Quark. That is why a
store listing for Quark can name photos, files or calendar events. Those entries describe what the app sends to your
Quark.

The Quark application and Quark server software include:

- No analytics or telemetry SDKs.
- No third-party advertising networks or tracking frameworks.
- No automatic crash-reporting uploads. On native apps (iOS, Android, and desktop), Quark keeps a local, redacted diagnostic log on your device (capped at about 1 MiB). Nothing leaves your device unless you open **Settings > About > View app logs** and explicitly save or copy it yourself.
- No AutoButler cloud database of your household accounts, files, photos, messages, or password vault.

If you visit an AutoButler website (such as `autobutler.org` or `quark.autobutler.org`), join a waitlist, or email `support@autobutler.org`, that communication is handled separately outside the self-hosted Quark software.

---

## 2. Where Your Data Lives

### On your Quark device

Your household's Quark stores your files, photos, videos, albums, calendar events, feeds, encrypted chat ciphertext, encrypted vault ciphertext, account credentials (stored as SHA-256 digests of auth keys the app derives from your password with a per-account salt, never raw passwords), and app preferences on drives attached to or built into that Quark.

### On your phone, computer, or browser

- **Preferences and saved Quarks:** Saved Quark addresses, theme, and local UI preferences are stored in platform preferences (`NSUserDefaults` on iOS, `SharedPreferences` on Android, local storage on web/desktop).
- **Credentials and keys:** On mobile and desktop apps, your active session token, unwrapped chat identity seeds, and unwrapped password vault key are stored in the platform secure keystore (iOS Keychain / Android Keystore / desktop secure storage via `flutter_secure_storage`) while you are signed in, and are deleted immediately when you sign out, switch accounts, remove the saved Quark, or when your session expires. On an iPhone the session token and the remote access pairing can be read by Quark while the phone is locked, once it has been unlocked after a restart, so photo backup can run overnight; both stay on that phone and are not carried to a new one. On the web, while you are signed in, your unwrapped chat identity seeds and unwrapped vault key are stored encrypted in browser storage (`IndexedDB`) under a non-extractable Web Cryptography `AES-GCM` 256-bit wrapping key so reloads, new tabs, and browser restarts stay unlocked without extra password prompts; both the encrypted records and the wrapping key are deleted when you sign out or your session expires. If you turn on biometric autofill on iOS or Android, your phone also keeps a copy of the vault key that only your fingerprint or face can open, and an encrypted copy of your vault entries so it can fill passwords in other apps. Both stay out of iCloud and Android backups, and are deleted when you turn biometric autofill off or sign out.
- **Saved chat messages for search:** On phones and desktops, the app keeps the text, author, and time of the channel messages it opens in one encrypted file, so you can search them. It can only be opened with a key in the platform secure keystore together with your unlocked chat identity. The file never leaves the device, is left out of iCloud and Android backups, and is deleted when you sign out. If the device has no secure keystore, nothing is saved. The web app saves no chat messages.
- **Local caches and certificate pins:** Thumbnail caches, offline kept albums, phone backup ledgers, phone calendar sync ledgers (cleared when sync is turned off or you sign out), and SHA-256 pins of self-signed local Quark TLS certificates are kept locally in app storage on your device.
- **Account deletion:** Any user can delete their own account in **Settings > Account > Account and data > Delete account**. Files, chat messages and calendar events stay on the Quark, and other accounts are not affected. [Delete your Quark account](./delete-account.md) lists what goes and what stays. An admin can wipe a Quark in **Settings > Updates and maintenance > Reset this Quark**.

---

## 3. Operating System Permissions

The Quark mobile apps declare only the permissions needed for specific features. You can deny or revoke any optional permission in your device's system settings; only the dependent feature stops working.

| Permission | Platforms | Why Quark requests it | When it is used |
| --- | --- | --- | --- |
| **Photo Library & Media Location** (`NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription`; Android `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_VISUAL_USER_SELECTED`, `READ_EXTERNAL_STORAGE`, `ACCESS_MEDIA_LOCATION`) | iOS, Android | Read photos and videos to back them up to your Quark, honor partial/selected-photo grants, preserve photo GPS EXIF coordinates during backup, and save downloaded photos/videos back to your library. | Only when you enable **Phone backup**, pick photos to upload, free up backed-up photos, or download media from your Quark to your device. |
| **Camera** (`NSCameraUsageDescription`; Android `CAMERA`) | iOS, Android, macOS, Windows, web browsers | Show your camera to the people in a channel's voice room, and, on iOS, take a photo directly when picking a file to upload to your Quark. Your picture in a voice room is end-to-end encrypted to the people in it, passes through your Quark, and is not recorded. | Only while your camera is turned on in a voice room you joined, or when you choose the camera inside an upload picker. You join every voice room with it off. It stops when you leave the room, and on a phone while the app is in the background. |
| **Microphone / Audio Recording** (`NSMicrophoneUsageDescription`; Android `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`) | iOS, Android, macOS, web browsers | Record a voice memo and save it directly on your Quark, record a voice message and send it, end-to-end encrypted, to a chat channel, or talk in a channel's voice room. What you say in a voice room is end-to-end encrypted to the people in it, passes through your Quark, and is not recorded. | Only while you actively record from **Files > Record** or with the microphone button in **Chat**, or while you are in a voice room you joined. While you are muted in a voice room, nothing the microphone hears is sent. A chat recording stops when the app goes to the background. A voice room you joined goes on, and hears you unless you are muted, while the phone is locked or another app is open, until you leave it. Nothing is recorded in the background. |
| **Calendar** (`NSCalendarsFullAccessUsageDescription`, `NSCalendarsUsageDescription`; Android `READ_CALENDAR`, `WRITE_CALENDAR`) | iOS, Android | Keep one dedicated calendar called **Quark** in your phone's own Calendar app in two-way sync with the calendar on your Quark. Quark creates, reads, and writes only the events inside that one **Quark** calendar and never reads your other calendars. If your phone syncs calendars through iCloud, private events (**Only I can see this**) stay out of that calendar unless you explicitly confirm storing them in iCloud. Turning sync off or signing out deletes the **Quark** calendar and its local sync ledger from your phone while keeping your events on your Quark. | Only when you turn on **Sync with this phone's calendar** in **Calendar > Sync**; Quark never asks at sign-in or before then. |
| **Local Network Discovery & Networking** (`NSLocalNetworkUsageDescription`, `NSBonjourServices` `_quark._tcp`; Android `INTERNET`, `ACCESS_NETWORK_STATE`) | iOS, Android | Discover Quark devices advertising `_quark._tcp` via mDNS on your home Wi-Fi, connect to your Quark over LAN or Remote Access, and check whether you are on Wi-Fi (for Wi-Fi-only phone backup). | When discovering Quarks on your home network and communicating with your saved Quark. |
| **Location When In Use** (`NSLocationWhenInUseUsageDescription`) | iOS | Required by iOS when accessing location metadata embedded in photos (EXIF GPS) for library backup and photo map features. Quark **never** tracks your live GPS location or reports where you are. | Only when reading location metadata embedded in your photos. |
| **Notifications & Exact Alarms** (`POST_NOTIFICATIONS`, `SCHEDULE_EXACT_ALARM`, `RECEIVE_BOOT_COMPLETED`) | Android | Display progress notifications during long background phone backups, show chat alerts whether the app is open or closed (they name the channel, never the message, and pass through no push service), deliver scheduled calendar event alerts and optional morning summaries on time, remind you when your phone has not backed up in 7 days (scheduled on the phone itself, with no push service), and restore scheduled local alerts after a phone reboot or app update. | Only when you enable chat alerts, calendar alerts, morning summaries, feed/backup notifications, or background phone backup. |
| **Notifications** (`UNUserNotificationCenter`, `aps-environment`) | iOS, macOS | Show chat alerts whether the app is open or closed (they name the channel or person, never the message), calendar event alerts, the notices in Quark's bell, optional morning summaries, and a reminder when your phone has not backed up in 7 days. While the app is closed, chat alerts use Apple's push service (section 5); on a Mac, only the app from the App Store can. The others do not. | Only after you allow notifications. |
| **Biometrics** (`NSFaceIDUsageDescription`; Android `USE_BIOMETRIC`) | iOS, Android | Fill passwords from your password vault in other apps and browsers with your fingerprint or face. Your phone does the check. Quark never receives your fingerprint or face data. | Only when you turn on biometric autofill for the vault. |
| **Background Sync & Media Playback** (iOS `UIBackgroundModes`: `audio`, `fetch`, `processing`, `BGTaskSchedulerPermittedIdentifiers`; Android `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `FOREGROUND_SERVICE_MICROPHONE`, `FOREGROUND_SERVICE_REMOTE_MESSAGING`, `WAKE_LOCK`) | iOS, Android | Keep music, chat voice messages, or a book being read aloud in your phone's own voice playing, with lock-screen controls when the app is in the background or the screen is off, keep a chat voice room you joined going the same way, let **Phone backup** continue uploading photos while the app is closed (respecting your Wi-Fi-only and charging-only settings), and, on Android, keep a connection open to your own Quark so chat alerts arrive right away. The book's text is spoken on your phone and is never sent to a speech service. | Only while playing audio in the Music player or voice messages from **Chat**, while **Read aloud** is reading a book, while you are in a voice room, when **Phone backup** is turned on, or, on Android, when you turn on **Instant chat alerts**. |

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

- **What is protected:** Chat messages, attachments, reactions, poll answers, and Vault entries are encrypted on your device using libsodium (`XChaCha20-Poly1305`) before leaving your device. The key to each chat channel is shared between members using `X-Wing`, a hybrid of `X25519` and `ML-KEM-768` designed so that a copy of the data taken today cannot be opened later by a quantum computer. The signatures that show who shared a key use `Ed25519`, which is not quantum-safe. Your chat identity keys and Vault keys are wrapped using keys derived from your login password and 16-word recovery phrase via `Argon2id` and `HKDF-SHA256` split keys — your Quark never receives the wrapping keys. Someone with disk access, a backup, or database access reads only ciphertext.
- **Metadata visible to the Quark:** The Quark still observes chat metadata needed to deliver messages: who belongs to a channel or DM, channel names/topics, when messages are sent/edited/deleted, ciphertext sizes, reactions/poll timing, read markers, typing indicators, online presence (within shared non-anonymous channels), and which messages an account saved.
- **Custom emoji are not end-to-end encrypted:** The Quark, and anyone with access to its drive or an unencrypted backup, can see the picture and name of every emoji your household adds. They cannot see which messages use one.
- **Chat nicknames and labels are not end-to-end encrypted:** The Quark, and anyone with access to its drive or an unencrypted backup, can see the nickname each person chooses, and the label they choose for each chat, as it can see usernames. Everyone with chat on your Quark can see a nickname, and everyone in a chat can see its labels. Neither ever appears in an anonymous channel. An admin can clear one but not choose it.
- **Threat-model limits:**
  - *Web app trust:* In a browser, the Quark server serves the web client code itself. Only the native iOS, Android, and desktop apps execute cryptography independently of the server.
  - *Public-key distribution:* The Quark distributes members' public keys. Your app remembers each member's keys the first time it sees them and stops sharing chat keys with that member if theirs later change, until you review the change. To confirm the keys were right from the start, two members can compare their **safety number** in person or over another channel they trust. Until they do, a compromised Quark that swapped a key before first contact would not be noticed. Safety numbers do not cover anonymous channels.
  - *Unlocked devices and prior copies:* While you are signed in, unwrapped chat seeds and your vault key stay in the platform secure keystore on mobile and desktop apps (and encrypted under a non-extractable browser key on the web) until you sign out or your session expires. Removing a channel member rotates keys for future messages, but cannot revoke copies or screenshots a member already saved.
  - *No admin recovery for Vault or lost keys:* If you lose both your password and your recovery phrase, neither an admin nor AutoButler can decrypt your Vault or chat history.

### Optional Remote Access and relay behavior

Remote Access is **off by default** and must be enabled by a Quark admin:

- **How it connects:** Enabling Remote Access enrolls your Quark and, when signed in at home, your native mobile/Linux apps into a private household network. AutoButler runs the coordination service that connects them (`https://quark.ts.autobutler.org`).
- **Encryption and relays:** All traffic between your devices and your Quark is end-to-end encrypted. Devices connect directly to each other whenever network firewalls allow. To find that direct path, and to carry traffic when there isn't one, your devices use relay servers run by a third party. **Neither the coordination service nor any relay can decrypt your traffic**, but the relays do see IP addresses. No files or photos are stored on AutoButler servers.
- **What the coordination service sees:** Household ID, public keys, a generated name for each device, basic device details such as the operating system, IP addresses, when each device is online, and pairing requests. Signing out on a phone stops and forgets that device's pairing, and an admin can disable Remote Access for the whole household at any time.

### Local certificate pinning

On mobile and desktop apps, Quark pins the SHA-256 fingerprint of your Quark's self-signed HTTPS certificate per `host:port` on first connection. If a certificate changes unexpectedly (for example after a reset or an attempted network interception), the app refuses to connect until you explicitly choose **Forget certificate** in host settings.

---

## 5. Optional External Requests

Outside of talking to your own Quark, and of Remote Access (section 4), the app and server contact other hosts only in these specific cases:

- **Device updates:** A Quark device looks for updates only when an admin turns on **Automatic updates**, which are **off by default**, or taps **Check for updates**. It then downloads signed update files from AutoButler's release server (`https://quark.releases.autobutler.org`), which is served by DigitalOcean's content delivery network (CDN). DigitalOcean can see your home's IP address, the time, and which files were requested. The address of the request names the type of device you have. The request carries no account, device ID, or file details, and none of your data is uploaded to or stored on the CDN. A Quark that runs in a container does not do this: you update it by replacing the container image.
- **Web app files:** The web app loads its code, drawing engine, and fonts from your Quark, not from a CDN.
- **Chat link previews (native apps only):** When you paste a URL into the chat composer on iOS, Android, or desktop, **your sending device** (never the Quark server and never recipients) performs a plain HTTP `GET` (no cookies, no credentials, no referrer, capped at 256 KiB HTML and a 5-second timeout) to extract `<title>`, Open Graph tags, and a small downscaled preview thumbnail (at most 96×96 PNG, 6 KiB), then encrypts the preview inside the message. You can dismiss the preview with **×** before sending. The web app never fetches link previews, and recipients never contact the linked site to display them.
- **Chat alerts on iPhone and Mac:** Apple requires its push service to wake a closed app. Once you allow notifications in the iPhone app, or in the Mac app from the App Store, your Quark stores a push token that Apple issues for the app on that device. When a chat message arrives for you, your Quark sends that token, and whether the app is a test build, to a relay AutoButler runs (`https://quark.push.autobutler.org`), and the relay asks Apple to wake the device. Every push carries the same fixed text, "New activity". Neither the relay nor Apple receives the message, the channel, the sender, or your account. The relay can see your home's IP address, the token, and the time. It does not log or store the address or the token, and only keeps hashed copies in memory, never on disk, to limit how often it is called. Apple can see the token, the time, and that the push is for Quark. Your device then asks your Quark directly which channel or person to name. If it cannot reach your Quark, the alert says only "New activity". Turning on chat's **Do Not Disturb** stops these pushes, and signing out deletes the token from your Quark. Android phones, and the Mac app downloaded outside the App Store, use no push service.
- **Photo map tiles and offline map packs:** By default, the photo map draws tiles from your Quark's own offline map pack with **no external requests**. An admin can optionally download a regional offline map pack by region name (never using photo coordinates) from GitHub Releases (`https://github.com/autobutler-org/quark/releases/download/map-packs/catalog.json`). Each user can also optionally switch to OpenStreetMap's public tile servers (`https://tile.openstreetmap.org/{z}/{x}/{y}.png`, unless disallowed by the Quark admin) or to their own custom tile server URL.
- **Looking up lyrics online:** **Off by default.** If an admin turns on **Look up lyrics online** (**Settings > Apps**), a person can ask for the lyrics of one song that has none saved. Only then, and only after they check what will be sent, your Quark (never the app) sends one HTTPS `GET` to LRCLIB (`https://lrclib.net/api/get`), a free lyrics database that needs no account, with that song's title, artist, album, and length. LRCLIB can see your home's IP address, the time, those song details, and that the request comes from the Quark software (its name and release). The request carries no cookie, account, device ID, file, or file name, has a 5-second timeout, and its answer is capped at 256 KiB. Your Quark never looks up lyrics by itself: not when it scans your music, not when a song plays, and not when the lyrics panel opens. The answer is remembered on your Quark so the same song is not asked about twice, and it is saved with the song (as a `.lrc` file beside it) only when the person taps **Save**. The lyrics LRCLIB holds are contributed by its users.
- **Google Drive import:** If you choose to import from Google Drive, you sign in with Google and your Quark downloads your files from Google with read-only access. Your Quark keeps the Google access token only for the import, then revokes and deletes it when the import finishes or you cancel it. Google handles the request under its own terms.
- **Showing photos on a TV:** When you cast photos, your Quark looks for TVs on your home network and the TV you pick loads those photos from your Quark. This stays on your home network, but it is not encrypted, because TVs do not support it. The link the TV uses opens only the photos being cast and stops working when the cast ends, or after six hours.
- **Release notes:** Tapping the app version or **"What's in this release"** opens the corresponding GitHub release page (`https://github.com/autobutler-org/quark/releases/tag/...`) in your browser.
- **Lensfun lens correction database:** Camera and lens correction profiles from the [lensfun](https://lensfun.github.io/) project (licensed under CC-BY-SA 3.0) are stored locally on the Quark device (`data/lensfun`) and matched offline against photo EXIF data. No runtime requests are sent to lensfun; tapping the attribution row in **Settings > About** opens `https://lensfun.github.io/` in your browser.
- **RSS/Atom Feeds and Followed Calendars:** When you explicitly subscribe to a web feed or follow an external iCalendar (`https://`) URL, your Quark fetches those user-chosen URLs on schedule. In Feeds, remote images in articles are blocked or proxied through your Quark so external servers do not receive your browser's IP directly.
- **Support and issue tracker links:** Tapping **Visit support page** (`https://quark.autobutler.org/support`) or **Report an issue** (GitHub) in **Settings > About** opens those pages in your device's browser.

---

## 6. Contact and Source Verification

Quark is open-source software — you can inspect every permission, network call, and cryptographic primitive directly in the repository:

- **Source code:** <https://github.com/autobutler-org/quark>
- **Privacy or security questions:** `support@autobutler.org`

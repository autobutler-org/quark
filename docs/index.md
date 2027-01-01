# Quark Docs

Quark is a self-hosted personal cloud that runs on a device in your home. This is the technical documentation
for contributors and people running their own instance.

Looking for setup instructions? Start with the [README](../README.md).

---

## Development

- [Architecture](./architecture/README.md) — how the backend, frontend and data fit together, with diagrams
- [Dev Onboarding](./dev-onboarding.md) — Get the codebase running locally
- [Container Image](./container.md) — running Quark in Docker or Kubernetes
- [Appliance Flashing](./appliance-flashing.md) — flashing and booting Quark NixOS images on ODROID-N2+ and Raspberry Pi 4B
- [NixOS Service](./nixos-service.md) — running Quark beside other services on a NixOS machine
- [UI Components](./ui/index.md) — How to edit the frontend
- [iOS Dev Setup](./ios-dev/README.md) — running the app on your own iPhone
- [iOS App Store Release](./ios-release.md) — building and publishing to the App Store
- [macOS Release](./macos-release.md) — building the Mac App Store package and the notarized disk image
- [Windows Release](./windows-release.md) — building the Microsoft Store package and the signed installer
- [Android Play Store Release](./android-release.md) — building and publishing to Google Play

## Features

- [Accounts and sharing](./guides/accounts-and-sharing.md) — members vs admins, homes and groups, sharing, sessions, account requests
- [Admin access to other accounts](./design/admin-access-to-accounts.md) — proposed: privacy by default for family accounts, consent-based help, audited break-glass, and keeping `#1912`
- [One account key hierarchy](./design/account-key-hierarchy.md) — accepted: one identity per account for chat and the vault, a separate device key for files, and no escrow
- [Household handover](./design/household-handover.md) — proposed: how a family gets in when the admin cannot
- [Off-site backup](./design/offsite-backup.md) — proposed: encrypted off-site copies (rotated away USB drive, bring-your-own S3/Backblaze B2, or a friend's Quark), portable recovery key, restore steps, cost, and alerts
- [Opening a backup drive on a replacement Quark](./design/backup-drive-restore.md) — proposed: how a replacement Quark recognizes and restores a backup drive when the old Quark is gone
- [Two-way calendar phone sync](./design/calendar-phone-sync.md) — proposed: syncing Quark's calendar with the phone's own calendar app
- [Correcting a book's details](./design/book-corrections.md) — fixing a title, author, series or cover without changing the file
- [How Quark renders a book](./design/book-reader.md) — rendering engine, locator, block model, pagination, and follow-up hardening
- [Looking up a word in a book](./design/book-lookup.md) — proposed: offline Quark dictionary packs, privacy boundary, opt-in Wikipedia and translation, and lookup UI
- [Reader brightness and warmth](./design/reader-brightness.md) — proposed: in-reader warmth filter, screen brightness on iOS and Android, dark/sepia interaction, and Aa panel placement
- [Hyphenation for justified text](./design/book-hyphenation.md) — proposed: pure-Dart TeX-pattern hyphenation, audited pattern dictionaries, metadata language detection, Aa panel switch, and follow-up tickets
- [Reading a book aloud](./design/read-aloud.md) — proposed: on-device voices, word and sentence highlighting, controls, background playback, and offline behavior
- [Offline books](./design/offline-books.md) — proposed: keeping books on this device, offline reading, and syncing progress and notes back
- [Book catalog for other reading apps](./design/opds-catalog.md) — proposed: browsing and downloading your Quark books from KOReader and other reading apps with scoped device passwords
- [Keeping your place in step with KOReader](./design/koreader-sync.md) — proposed: syncing reading progress between Quark and KOReader e-ink devices
- [OpenSubsonic-compatible music API](./design/opensubsonic.md) — proposed: exposing Quark's music library to third-party Subsonic players with per-device app passwords and direct streaming
- [Classical music library](./design/classical-music.md) — proposed: file-tag classical data model (composer, work, movement, recording), browsing UX, and PostgreSQL schema
- [Music playlists, smart playlists, and library search](./design/music-playlists.md) — proposed: playlist import and export with path matching, portable smart playlists at 100k tracks, and upgraded PostgreSQL music search
- [Public holidays on the calendar](./design/calendar-holidays.md) — proposed: offline holiday data, country/region and observance choices, read-only layer, and follow-up tickets
- [Offline lyrics for the music library](./design/music-lyrics.md) — proposed: local lyric source order, synced display and scrolling, editing and saving back, storage cost, and optional lookup privacy review
- [Downloading music to this device](./design/offline-music.md) — proposed: one copy per song in private app storage, encryption at rest, storage cap and mobile data rules, keeping downloaded playlists and artists in step, offline playback and queued play counts, and build slices
- [Browsing the photos and files on this phone](./design/local-file-explorer.md) — proposed: an iOS and Android page that needs no Quark, folder and photo permissions, privacy boundaries, and how it differs from demo mode
- [Phone photo backup status](./design/phone-backup-status.md) — proposed: how phones and the Quark agree photos are safe, unified per-phone and library status, and honesty after deletes and edits
- [Backing up folders from a computer](./design/computer-backup.md) — accepted, not built: opt-in one-way copies of chosen folders such as Downloads and Documents, what is skipped, what changed and deleted files do, and limits on a small Quark
- [Mounting Quark as a network drive (WebDAV)](./design/webdav.md) — proposed: mounting Quark from Finder, Linux, Android, and Explorer with per-device app passwords, streaming VFS access, and trash/events parity
- [The Quark app on macOS and Windows](./design/desktop-app.md) — proposed: the desktop apps with the in-app connection, distributed through the Mac App Store and the Microsoft Store, with build slices and open questions
- [Queue and shuffle behavior in the music player](./design/music-queue-shuffle.md) — proposed: four-layer queue model, shuffle bags and album shuffle, repeat rules, lane isolation, lock-screen and gapless interaction, and follow-up tickets
- [PowerPoint embedded fonts](./design/pptx-embedded-fonts.md) — proposed: OOXML font encodings, embedding license checks, per-deck storage, scoped Flutter loading, viewer fonts, and export round-tripping
- [Taking over a smart frame or tablet](./guides/frame-owner-safety.md) — the risks you take on: warranty, bricking, backups, privacy, updates and your home network
- [Home network VLANs and Home Assistant](./guides/vlan-and-home-assistant.md) — where Quark goes on a segmented network, firewall and mDNS rules between VLANs, and running Home Assistant beside it
- [Bluetooth music output from a Quark display frame](./design/frame-bluetooth-audio.md) — proposed: audio paths for Android frames and NixOS kiosks, NixOS vs backend D-Bus boundary, keyboard-free pairing, reconnect rules, security, and follow-up tickets
- [Authentication](./auth.md) — local auth setup, login, recovery
- [Chat Security](./chat-security.md) — end-to-end encrypted chat: identity keys and the threat model
- [Chat that keeps working offline](./design/chat-offline.md) — proposed: offline reading, durable outbox, reconnect catch-up, and key handling
- [Voice rooms in Chat](./design/chat-voice-calls.md) — built, except a measured limit on people and rooms that go on with the phone locked: an always-open voice room, with cameras, in every channel and direct message, forwarded by the Quark and end-to-end encrypted, reached away from home over the existing tunnel, with why LiveKit and the measurement plan
- [Vault rollback detection](./design/vault-rollback-detection.md) — proposed: detecting a Quark that rolls back, swaps, or drops vault items, and removing global item ID leaks
- [Native password autofill](./architecture/native-autofill.md) — biometric vault unlock, shared encrypted cache, Android `AutofillService`, iOS AutoFill extension, trust boundaries, and remaining setup/testing
- [Custom Domain for Remote Access](./custom-domain.md) — pointing a subdomain at your Quark's Tailscale MagicDNS name via CNAME
- [Remote access without Autobutler](./remote-access-continuity.md) — the 6-month notice commitment, what keeps working at home, and switching to another connection server
- [Running your own connection server](../deploy/headscale/README.md) — Headscale, provisioning and an embedded relay, with Docker Compose or systemd
- [Remote access without Autobutler's server](./design/remote-access-independence.md) — accepted: control-plane and relay dependencies, independent options, `#4274`/`#4469` relay decision and measurement plan, field migration, and follow-up tickets
- [Opening a share link from outside the household](./design/public-share-links.md) — proposed: a relay that forwards encrypted bytes to the Quark, certificates and DNS, threat model, the public router, infrastructure, and build slices
- [Privacy Policy & Security Disclosures](./privacy-policy.md) — data practices, OS permissions, household security, and optional external requests
- [Delete Your Quark Account](./delete-account.md) — how to delete an account, what goes with it and what stays; the link the app stores ask for

## Reference

- [API (Swagger)](./swagger/index.html) — Auto-generated API docs (start the backend first)
- [Competitive Analysis](./competitive-analysis.md) — how Quark compares to consumer NAS software and file managers

# Architecture

<!-- cspell:ignore IGES webdavs -->

Detailed architecture notes for Quark. The one-page summary is [`ARCHITECTURE.md`](../../ARCHITECTURE.md) at the
repository root; everything here expands on it. Diagrams are Mermaid, so GitHub renders them inline.

| Doc                                   | Covers                                                         |
| ------------------------------------- | -------------------------------------------------------------- |
| [System context](system-context.md)   | deployment, clients, storage devices, remote access            |
| [Backend](backend.md)                 | layers, startup, dependency graph, middleware, background work |
| [Request flows](request-flows.md)     | auth, streaming upload, live events, background jobs           |
| [Data](data.md)                       | the PostgreSQL database, schema, VFS, the vault                |
| [Encryption keys](keys.md)            | the account and device key trees, what each opens, and the rules a new encrypted feature follows |
| [Device file encryption](device-file-encryption.md) | specified, not built: what is encrypted on disk, the device and volume keys, the storage format, converting existing files, and recovery |
| [Network drive (WebDAV)](webdav.md)   | `/dav/` mount architecture, `dav:*` device passwords, locks, quota, Avahi `_webdavs._tcp`, OS clients, and `litmus` runbook |
| [Vault passkeys](vault-passkeys.md)   | WebAuthn passkey plaintext schema, E2EE rationale, and ETag/If-Match concurrency |
| [Native password autofill](native-autofill.md) | iOS AutoFill extension and Android `AutofillService`, biometric keystore, shared encrypted cache, test vectors, and trust boundaries |
| [Push notifications and background sync](push-notifications.md) | zero-knowledge APNs wake relay (`cmd/push-relay`), scoped wake secrets, iOS `NotificationServiceExtension`, and Android zero-Google background sync |
| [Durability](durability.md)           | what survives a crash or power cut, and the residual risk      |
| [Backup](backup.md)                   | what a snapshot holds, the chat export, restoring chat, and backup reminders |
| [Version history](versions.md)        | file snapshots: storage, retention, restore, following moves   |
| [Photo edits](photo-edits.md)         | Save, Save as copy and Revert, rendering on the Quark, light and color |
| [Archive and private collection](photo-visibility.md) | Per-account archived and private photos: what each hides, unlocking, derived data |
| [Capacity](capacity.md)               | concurrency model, measured load limits, what to fix first     |
| [Frontend](frontend.md)               | Flutter app layers, routing, the widget package                |
| [Styling](styling.md)                 | design tokens, the theme, and what keeps pages visually consistent |
| [Build and tooling](tooling.md)       | code generation, checks, how the knowledge base stays true     |
| [Video playback matrix](video-playback-matrix.md) | how trimmed and remuxed clips hide their lead-in, and what each player shows |
| [Read-only documents](read-only-documents.md) | read-only document, presentation, workbook, and Markdown viewers, previews API, and document properties |
| [Music library](music-library.md)    | scan, tags, cover art, and search for local music              |
| [STEP and IGES](cad-formats.md)       | how CAD files would reach the 3D model viewer: the mesh hand-off and where tessellation runs |
| [PostgreSQL for development](postgres-dev.md) | the local instance, `QUARK_DATABASE_URL`, and the database tests |
| [Moving to PostgreSQL](postgres-move.md) | moving an old install's `quark.db` into PostgreSQL, on start or with `quark move-to-postgres` |
| [Moving a whole Quark](bundle.md)     | `quark bundle`: a new install from a bundle of an existing one |
| [NixOS OTA updates](nixos-ota.md)     | signed Nix closure pulls, boot staging, health checks, and rollback |

These pages describe structure, which changes slowly. For what Quark does feature by feature, the inventory is
[`docs/user-journeys/`](../user-journeys/README.md); for where files go and what the checks enforce, it is
[`AGENTS.md`](../../AGENTS.md). When a diagram here disagrees with the code, the code wins — fix the diagram.

# Phone photo backup status

<!-- cspell:ignore PhotoKit MediaStore hostfs storageutil accessutil eventbus dentry dHash dHashes jsonl EINVAL -->

**Status: Proposed** (#3701, part of #3569, beside #285). Nothing new in this design is built yet; the document
audits the two backup-status systems that have already landed on `origin/main`, specifies how to unify and harden
them into one honest status model, and breaks the remaining work into numbered build tickets for owner sign-off.
No app code is changed in this pull request.

## The design in short

When someone opens Photos on their phone or on a laptop at home, they want one plain, trustworthy answer:
**are the photos on each of my phones actually safe on my Quark?**

Four rules hold throughout:

1. **Agreement is byte-for-byte and durable.** A photo counts as safely stored only after the server has flushed
   the exact bytes to disk, verified the SHA-256 content hash and byte size before renaming it into place, synced
   the parent directory, and recorded the hash in PostgreSQL — or confirmed an existing readable, non-trashed copy
   with that exact SHA-256 already on disk.
2. **One truth across every device.** Today `origin/main` has two disconnected status systems: automatic phone
   backup's local JSONL ledger (`/photos/phone-backup`) and the cross-device `photo_backup_devices` table
   (`/photos/backup`), which only records manual uploads and compares timestamps rather than verified hashes. This
   design unifies them so every phone publishes its reconciled status to the server and every screen shows the
   same numbers, clearly dated when viewing another phone.
3. **Plain words, never over-claiming.** When full access is granted and the Quark confirms every item, the screen
   says **"All 4,212 photos on this phone are safe"**. When items are missing, it says **"38 not yet"** (tappable
   to see their thumbnails). Under limited access, offline checks, iCloud-only originals, unplugged drives, or an
   unfinished server hash index, the copy states the exact boundary and never implies completeness it cannot prove.
4. **Honest after deletes, edits, and at 50,000+ photos.** Deleting or trashing a photo drops it from safe counts
   immediately; editing a photo on the Quark keeps its original hash recognized so the phone never falsely flags
   "Deleted on Quark"; unplugging a USB backup drive shows "drive disconnected" instead of "deleted"; and batched
   PostgreSQL `ANY($1)` lookups plus a library hash epoch keep 50,000-photo libraries fast on low-power hardware.

### Naming

In Quark, "backup" also refers to the snapshot backup of the whole Quark to an external drive (`pkg/backup`,
`backup_jobs`, JN-SD-008). In user-facing copy, people expect "Phone backup" and "Backup status", so the UI keeps
those words and separates the two rings of safety clearly ("safe on your Quark" vs "backed up to your backup
drive"). In Go, SQL, and HTTP routes, the existing `photo_backup_devices`, `photo_backup_uploads`, and
`/api/v0/photos/backup-devices` names stay in place so all changes are additive and backward-compatible.

## What exists today on `origin/main`

When #3701 was originally filed, Quark had no automatic phone backup. Since then, **two separate systems** landed
on `origin/main` and do not share state:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Automatic phone backup (#285, #4160–#4170, #4181) | Lists photos and videos via `photo_manager` (`RequestType.common`, including iOS Live Photo companion videos), hashes each file (SHA-256), dedupes via `POST /api/v0/photos/known-hashes`, uploads via resumable sessions with `conflict=keepBoth` and `sha256`, writes an append-only JSONL ledger per account, and dates files via `setModifiedTime`. Supports home folder or shared library, plus iOS/Android background runs. | `lib/controllers/phone_backup_controller.dart`, `lib/services/phone_backup_ledger*.dart`, `lib/services/phone_backup_library*.dart`, `lib/services/photo_hashes_service.dart` |
| Phone-only backup status & pending list (#4166, #4452, #4736) | Reconciles local ledger hashes against `POST /api/v0/photos/known-hashes` on full runs and `checkLibrary()`, marking missing hashes `removedOnQuark` without re-uploading them automatically. Renders a status line and pending banner in Photos, `/photos/phone-backup`, and `/photos/phone-backup/pending`. | `lib/pages/phone_backup_page.dart`, `lib/pages/phone_backup_pending_page.dart`, `lib/widgets/photos/phone_backup_status_line.dart`, `lib/widgets/photos/phone_backup_pending_line.dart`, `packages/quark_widgets/lib/src/photos/phone_backup_*.dart` |
| Free up space (#4168) | Re-verifies every candidate asset's SHA-256 against `known-hashes` right before invoking the OS trash/Recently Deleted prompt. | `lib/controllers/phone_free_up_controller.dart` |
| Server-side upload durability & hash index (#4160, #4212, #4736) | Resumable upload commits call `f.Sync()`, verify staged SHA-256 before placement (`422 ErrChecksumMismatch` on mismatch), link/rename with `SyncFile` + `SyncDir`, and immediately call `photos.StoreContentHash` for images and videos. `BackfillHashes` fills missing hashes on startup. | `internal/files/upload.go`, `internal/files/handlers_transfer.go`, `pkg/vfs/internal/hostfs/hostfs.go`, `pkg/util/storageutil/durable.go`, `internal/photos/duplicates_backup.go`, `internal/photos/library.go` |
| Cross-device backup record (#3569, migration 059) | PostgreSQL tables `photo_backup_devices` and `photo_backup_uploads`, routes `GET`/`PUT`/`DELETE /api/v0/photos/backup-devices` and `POST .../uploads`, and `/photos/backup`. Only wired to manual uploads in `PhotosController` (`lib/controllers/photos_controller.dart:278`). | `internal/db/migrations/059_photo_backup_devices.up.sql`, `sql/queries/photo_backup.sql`, `internal/photos/handlers_backup.go`, `lib/controllers/photo_backup_controller.dart`, `lib/pages/photo_backup_page.dart`, `lib/utils/photo_backup_status.dart` |

### Gaps found by auditing `origin/main`

1. **Split brain between the two backup screens.** `PhoneBackupController` never calls `PhotoBackupReporter` or
   `/api/v0/photos/backup-devices`. Someone who turns on automatic phone backup and opens **Backup** from the Photos
   bar (`/photos/backup`) sees 0 photos copied — or a stale manual-upload count — even while `/photos/phone-backup`
   says all 4,212 photos are backed up. Meanwhile, another device (a laptop browser or another phone) cannot see
   automatic backup status at all.
2. **Timestamp heuristic instead of verified counts on `/photos/backup`.** `photoBackupStatus`
   (`lib/utils/photo_backup_status.dart:19`) compares `library.newestAt` (phone clock) against `lastUploadAt`
   (Quark clock). Uploading one photo today makes `/photos/backup` say *"Nothing new on this device since the last
   copy"* even if 3,000 older photos were never copied or were deleted on the Quark after upload.
3. **Images-only library probe and unnamed devices.** `readDevicePhotoLibrary`
   (`lib/services/device_photo_library.dart:14`) queries `RequestType.image` only, ignoring videos, and collapses
   `limited` permission into `null`. `photo_backup_devices` has no device name column, so two iPhones both display
   as *"iPhone or iPad"* even though `PhoneBackupSettings.phoneName` already holds the user's phone name.
4. **Mismatched staleness thresholds.** `PhoneBackupConfig.catchUpAfter` is **7 days** while
   `PhotoBackupConfig.staleAfter` is **30 days**.
5. **Quark-side photo edits trigger false "Deleted on Quark".** `EditStore.Save` (`internal/photos/edit.go:341`,
   `mode=replace`) copies the original to `.quark-originals/<name>` and overwrites the file with the rendered edit,
   leaving `photo_hashes` un-updated until a later render/backfill, at which point `content_hash` changes to the
   edited bytes. On the next reconciliation, `known-hashes` stops finding the phone's original SHA-256 and flips
   the photo to `removedOnQuark = true` ("Deleted on Quark"), even though both the edited photo and its original
   are safely stored on the Quark.
6. **Unplugged USB drives trigger false "Deleted on Quark".** `ExistsIn` (`internal/photos/duplicates_backup.go:845`)
   returns `false` when `vfs.FilesFS` cannot find a drive's namespace, and `FindByContentHash` immediately deletes
   the `photo_hashes` row! Unplugging a USB drive that holds backed-up photos makes the phone mark all of them as
   deleted on the Quark and purges their cached hashes.
7. **Async delete cleanup and un-indexed trash restores.** `trash.FinishDelete` (`internal/trash/cleanup.go:104,146`)
   drops `photo_backup_uploads` and `photo_hashes` asynchronously in a goroutine, creating a race window after
   delete. Conversely, `trash.Restore` (`internal/trash/trash.go:209`) moves the file back without re-indexing its
   content hash, so a restored photo stays "missing" in `known-hashes` until viewed or server restart.
8. **Duplicate merge drops device upload provenance.** `carryPhotoRows` (`internal/photos/duplicates_backup.go:1080`)
   carries favorites, albums, tags, rotation, and location edits onto the kept copy, but not `photo_backup_uploads`.
9. **Incomplete hash index causes false negatives.** `KnownHashes` warns that a hash left out only means *"not
   known yet"*, not *"not on the Quark"*, yet returns no `indexComplete` flag — so `_reconcileLedger` can mark
   un-indexed photos as deleted on the Quark while `BackfillHashes` is still running.
10. **Scaling bottlenecks for large libraries.** `KnownHashes` runs one SQL query per hash (up to 1,000 queries per
    HTTP batch; 50,000 queries for a 50k library) because of a leftover SQLite compatibility comment even though
    Quark is now PostgreSQL-only (`sqlc.yaml`). `PhoneBackupPage` and `PhoneBackupPendingLine` re-send every ledger
    hash on every open, and `FilePhoneBackupLedger` appends forever with no compaction.

## How the server and phone agree a photo is safely stored

A photo or video is **never** counted as safe on the Quark just because an HTTP request was sent or a filename
exists. Agreement requires three stacked guarantees: exact byte identity (content hash + size), durable storage
before acknowledgment, and ongoing verification against the live library.

```mermaid
flowchart LR
    P["Phone asset<br/>(size + SHA-256)"] -->|"1. POST /photos/known-hashes"| KH{"Already on Quark?<br/>(hash + size + readable)"}
    KH -->|"Yes (exact match)"| OK["Agreed safe<br/>(record in ledger + device summary)"]
    KH -->|"No"| S1["2. POST /files/upload-session<br/>(totalSize, sha256, keepBoth)"]
    S1 -->|"Existing: true<br/>(same path, size, SHA-256)"| OK
    S1 -->|"Session opened"| S2["3. PUT chunks<br/>(strict Content-Range)"]
    S2 -->|"Final byte"| C["4. Server commit:<br/>f.Sync -> verify SHA-256 & size<br/>-> atomic Link/Rename -> SyncDir<br/>-> StoreContentHash"]
    C -->|"422 mismatch"| R["Discard staged file;<br/>phone retries once"]
    C -->|"200 {complete, path, sha256}"| V{"Phone checks<br/>complete && sha256 == expected"}
    V -->|"Match"| OK
```

### 1. Content hash and exact size check

- **Phone side:** `PhoneBackupLibrary.open` opens the asset's original file (`entity.originFile` and, for iOS Live
  Photos, `entity.originFileWithSubtype`), reads exact byte length `source.size` (rejecting 0-byte files as
  `PhoneBackupFailureReason.empty`), and streams the file once through SHA-256 (`sha256OfFile`) into 64 lowercase
  hex characters. Before uploading, `_uploadAsset` re-checks `file.source.size == expected.size` to catch an edit
  that landed between hashing and uploading.
- **Server upload session (`internal/files/upload.go`):**
  - `CreateSession` validates `TotalSize > 0` and the 64-char lowercase hex `SHA256`.
  - Every `PUT /api/v0/files/upload-session/{id}` chunk validates `Content-Range` strictly (`0 <= start <= end <
    total`, exact body length, matching session `totalSize`), so a truncated or oversized transfer can never commit.
  - At `commit` / `commitDB`, after `offset == totalSize`, the server streams the staged file through SHA-256 and
    compares it to `sess.sha256`. Any mismatch ends the session with `422 ErrChecksumMismatch` and deletes the
    staged bytes **before** touching the destination directory.
- **Deduplication and collision check:**
  - Before uploading, the phone asks `POST /api/v0/photos/known-hashes` (batches of up to 1,000 SHA-256 hashes). A
    hash matches only when `photo_hashes` has an entry for a photo or video that is outside `.trash/` and
    `backups/`, readable by the caller (`accessutil.Read`), and still present on disk. This covers both the user's
    home folders and the household shared library (`#4181`), so a second phone or a Takeout import never re-uploads
    identical bytes.
  - Near-duplicate detection (`GET /api/v0/photos/duplicates`, 64-bit upright `dHash` with Hamming distance <= 10,
    tightened for low-signal images) is **strictly separate**. Near-duplicates are never treated as a backup match;
    only an exact SHA-256 match proves the original bytes are on the Quark.
  - At destination placement (`nameSession` / `placeUnderFreeName`), if the target filename is already taken, the
    server checks `other.Size == params.Size` first and hashes the existing file only on a size match. Identical
    bytes return `Existing: true` without duplicating the file; different bytes under `conflict=keepBoth` land
    under the next numbered name (or a single reserved number for Live Photo pairs via `Group`/`GroupNames`).
- **Adding `file_size` and `file_mtime` to `photo_hashes` (new hardening):**
  - Today `KnownHashes` stats disk only for existence (`ExistsIn`). Adding `file_size BIGINT` and
    `file_mtime TIMESTAMPTZ` to `photo_hashes` (populated by `StoreContentHash` and `StorePhotoHashes`) lets
    `KnownHashes` verify on the exact same `fsys.Stat()` syscall that the file on disk still has the size and
    modification time it had when hashed. If a file was overwritten outside Quark (for example over SMB),
    `KnownHashes` detects the mismatch immediately, invalidates the stale hash row, and stops claiming the old
    hash is present.

### 2. Durable write before agreement

No upload is confirmed to the client until the bytes and directory entry survive a sudden power cut:

1. **Staged on the target drive:** Partial chunks write to `.quark-uploads/upload-*.part` on the target storage
   device itself (internal drive or USB drive, `#3970`), never in `/tmp` on another filesystem.
2. **File flush (`f.Sync()`):** `commit` / `commitDB` calls `f.Sync()` on the staged file, and `hostfs.MoveFileIn`
   calls `storageutil.SyncFile` before placing it.
3. **Atomic placement + directory sync (`SyncDir`):** `hostfs.MoveFileIn` uses `os.Link` (for `IfNoneMatch: "*"`)
   or `os.Rename`, then calls `storageutil.SyncDir` on the destination directory. On filesystems without hard
   links (exFAT/NTFS USB drives), `WriteFileAtomicExclusive` writes to a temp file, runs `tmp.Sync()`, commits
   atomically, and calls `SyncDir` (ignoring `EINVAL` on filesystems that do not support directory fsync).
4. **Database durability:** PostgreSQL runs with `fsync = on` (enforced at startup by `checkPostgresDurability` in
   `internal/db/connect.go:133`). Immediately after `WriteFile` returns, `handlers_transfer.go:752` writes the
   verified SHA-256 into `photo_hashes` via `photos.StoreContentHash` (and, under this design, records the upload
   in `photo_backup_uploads` if the session carried a `backupDeviceId`) **before** sending `200 OK`.
5. **Client acknowledgment rule:** `PhoneBackupController` writes a ledger entry only when `accepted.complete` is
   `true` **and** `accepted.sha256 == expected.sha256` (or when `known-hashes` confirmed the hash). For an iOS Live
   Photo, the asset counts as safe only when **both** `mainPart` (still) and `livePart` (companion `.mov`) are
   agreed. If the network drops after commit but before the phone reads `200 OK`, the next run's `known-hashes`
   check (or `CreateSession`'s `Existing: true`) discovers the durably committed file and reconciles cleanly with
   zero duplicate copies.

## Per-phone and per-library status

This design retires the split between `/photos/phone-backup` (local ledger only) and `/photos/backup` (manual
uploads only) in favor of **one unified backup status model** with two levels: per-phone status and per-library
status.

### Per-phone status (one record per account + app install)

Each phone or browser install keeps its stable random `client_id` (`BackupDeviceIdentity.id()`, 24 alphanumeric
characters stored locally). Every time automatic phone backup finishes a run, completes a `checkLibrary()`
reconciliation, or a manual upload completes on any device, the app reports its status to
`PUT /api/v0/photos/backup-devices/{id}`.

Each `photo_backup_devices` row stores:

- **Identity & settings:** `user_id`, `client_id`, `label` (from `PhoneBackupSettings.phoneName`, editable by the
  user; defaults to the device model or platform name), `platform`, `backup_enabled` (whether automatic phone
  backup is turned on), and `target_serial` (built-in `""` or chosen USB drive serial).
- **Server-owned upload provenance:** `last_upload_at` and the joined `photo_backup_uploads` rows (one row per
  present photo/video uploaded by that device, carried across moves and dropped on delete).
- **Phone-reported reconciled snapshot:** `library_access` (`full`, `limited`, `denied`, `unsupported`),
  `library_count` (total photos + videos visible to Quark via `RequestType.common`), `safe_count` (items on the
  phone whose hashes the Quark confirmed), `pending_count` (items waiting or uploading), `failed_count`,
  `waiting_icloud_count`, `removed_on_quark_count`, `library_newest_at`, `newest_safe_at`, `last_finished_at`, and
  `library_checked_at` (stamped by the Quark's clock when received).

**Why store both server provenance and phone-reported counts?**

- **This phone (live view):** The phone has direct access to its local library, thumbnails, and ledger. It
  reconciles against `known-hashes`, displays live counts immediately, lets the person tap through to
  `/photos/phone-backup/pending` to inspect the exact missing thumbnails, and lets them tap **Back up now** or
  **Retry**.
- **Another phone (viewed from web, tablet, or a second phone):** The other phone is not here right now, so the
  Quark serves its last reconciled snapshot beside `library_checked_at` ("Checked 3 hours ago") **and** compares
  `photo_backup_uploads` against what is on the Quark right now. If someone deleted 12 photos from Mom's iPhone on
  the Quark after Mom's iPhone last checked in, the server computes `deletedSinceReport = 12` (see Honesty below)
  so the web view never lies and says "All safe" after a Quark-side deletion!
- **Web browsers and desktop uploads:** A browser cannot inspect a computer's photo library (`library_access =
  'unsupported'`). It appears only after uploading photos, showing how many photos it copied and when, while
  explicitly stating it cannot check what else is on that computer.

### Per-library status

Above the per-phone cards, the unified status screen shows a concise **Library summary** scoped to the signed-in
account:

1. **Phone coverage rollup:** How many enabled phones are caught up vs still have items not yet safe (for example,
   *"2 of 2 phones are up to date"* or *"1 phone has 38 photos not yet on your Quark"*).
2. **Library totals on this Quark:** Total photos and videos currently stored in the account's readable library
   (personal library, plus the household **Shared library** count when `#4181` is enabled), so the user can see
   what is stored at home even after they free up space on their phones.
3. **Storage and index health guards:**
   - **Disconnected USB drive:** If any device's `target_serial` (or any drive holding `photo_backup_uploads` rows
     for the account) is currently unplugged, surface a clear notice (*"Waiting for Family Drive to be plugged
     in"*) rather than counting its photos as missing or deleted.
   - **Library index catching up:** If `IndexControl` reports `BackfillHashes` is still running or paused, show
     *"Finishing library check (8,400 of 12,100 checked)"* so the user understands why freshly imported or restored
     photos are still being verified.
4. **Second ring of safety (Quark drive backup cross-link):** A single quiet line at the bottom of the library
   summary distinguishes *"safe on your Quark"* (protects against losing a phone) from *"backed up to your backup
   drive"* (protects against losing the Quark itself, `pkg/backup`, JN-SD-008): e.g., *"Quark backup drive: up to
   date (yesterday)"* or *"Quark backup drive: not set up yet"* with a link to Settings > Storage. (Admins see the
   action link; non-admin household members see a plain read-only status or nothing, per Open Question 6.)

### Privacy and scoping

- Every route and SQL query filters by `access.Principal().UserID`. A `client_id` owned by another account matches
  nothing on `PUT`, `POST .../uploads`, or `DELETE`.
- **No phone filenames or asset IDs leave the phone** in device reports — only counts, timestamps, platform, and
  the user-chosen label.
- **Admins see only their own devices** in this design. Adding an optional household-wide admin health summary
  (device labels, last backup time, and safe/pending counts — no photos or filenames) is Open Question 5.
- Deleting an account cascades `photo_backup_devices` and `photo_backup_uploads`. Forgetting a device deletes only
  its tracking rows and never touches photos on disk.

## What the person sees in plain words

Copy follows Quark's audience rule: plain, calm words a parent understands, no jargon ("SHA-256", "ledger",
"reconcile", "hash"), and strict honesty about what Quark actually knows.

### Unified screen structure

One screen at **`/photos/backup`** (with `/photos/phone-backup` kept as an alias/redirect so existing links and
Settings > Phone backup continue working):

1. **Photos grid top line & banner (on phones with backup enabled):**
   - While running: **`Backing up 4,174 of 4,212`** (with spinner; tapping opens `/photos/backup`).
   - When pending items exist: **`38 not yet on your Quark`** (compact chip/banner: **`38 not yet`**; tapping opens
     `/photos/phone-backup/pending` with thumbnails of those exact 38 items).
   - When caught up: **`All 4,212 photos on this phone are safe · 2 hours ago`** (tapping opens `/photos/backup`).
   - When limited access: **`All 840 photos you shared are safe`** (never claims the whole phone).
   - When offline: **`4,212 photos safe as of yesterday · Offline`**.
2. **Backup status page (`/photos/backup`):**
   - **Library summary card** at top (phone coverage rollup, library totals, any unplugged drive or indexing note,
     and the one-line Quark drive backup link).
   - **This phone** card first (when on iOS/Android): plain-English headline, last finished backup, safe count,
     tappable **"38 not yet"** row opening `/photos/phone-backup/pending`, newest safe capture date, iCloud-only
     count if non-zero, **Back up now** button, and inline failure list with **Retry** / **Retry all**.
   - **Your other devices** list below: one card per other phone or browser with its user-chosen name
     (*"Mom's iPhone"*, *"Dad's Pixel"*), plain-English headline, **"Checked [time]"** timestamp, facts underneath,
     and **Remove from this list** (with confirmation; photos stay on the Quark).

### State-to-copy decision table

Evaluated in priority order by a single pure function (`photoBackupDeviceVerdict`) so every test covers every
boundary:

| Priority | Condition | Headline (this phone) | Headline (other device, viewed remotely) | Secondary note / action |
| --- | --- | --- | --- | --- |
| 1 | `library_access == 'denied'` | **"Quark can't see this phone's photos"** | **"[Name] hasn't allowed photo access"** | *"Allow photo access in this phone's settings to check and back them up."* |
| 2 | Target USB drive unplugged (`!targetDriveOnline`) | **"Waiting for [Drive] to be plugged in"** | **"[Name] is waiting for [Drive]"** | *"Plug in [Drive] to finish checking and backing up. Photos already copied to it stay safe on the drive."* |
| 3 | Actively uploading (this phone) | **"Backing up 4,174 of 4,212"** | *(shows last checked state)* | *"38 left"* |
| 4 | `failedCount > 0` | **"3 couldn't be backed up"** | **"[Name]: 3 couldn't be backed up"** | *"4,171 photos are safe."* + **Retry all** (this phone) |
| 5 | `deletedSinceReport > 0` (remote only) | *(n/a — live reconciled)* | **"12 photos from [Name] were deleted on your Quark"** | *"Checked [date]. Open Quark on [Name] to check what's left."* |
| 6 | `pendingCount > 0` or `removedOnQuarkCount > 0` | **"38 not yet on your Quark"** *(banner: **"38 not yet"**)* | **"[Name]: 38 not yet on your Quark"** | *"4,174 of 4,212 photos on this phone are safe."* (Lists *"5 deleted on your Quark"* separately when `removedOnQuarkCount > 0`.) |
| 7 | `waitingICloudCount > 0` (local items all safe) | **"4,180 photos on this phone are safe · 32 are only in iCloud"** | **"[Name]: 32 photos are only in iCloud"** | *"Download them in Apple Photos to copy them to your Quark."* |
| 8 | Stale: enabled and no finished run (or check-in) in **7 days** | **"This phone hasn't backed up in 9 days"** | **"[Name] hasn't checked in for 9 days"** | *"Open Quark on Wi-Fi to catch up."* |
| 9 | `library_access == 'limited'` and 0 pending | **"All 840 photos you shared with Quark are safe"** | **"[Name]: 840 shared photos were safe"** | *"Quark can only see the photos you picked. Other photos on this phone may not be on your Quark."* + **Change which photos** |
| 10 | `library_access == 'unsupported'` (web / desktop) | **"412 photos copied from this browser"** | **"[Browser/Computer]: 412 photos copied"** | *"Last copied Oct 14. A browser can't check what else is on this computer."* |
| 11 | `backupEnabled == false` and 0 safe | **"Phone backup is off"** | **"[Name]: backup is off"** | *"Turn on Phone backup in Settings to copy this phone's photos to your Quark."* |
| 12 | `isQuarkUnverified` (offline, this phone) | **"4,212 photos were safe as of yesterday"** | *(n/a)* | *"Couldn't reach your Quark just now. Showing this phone's last check."* |
| 13 | `library_access == 'full'`, 0 pending, 0 iCloud, verified | **"All 4,212 photos on this phone are safe"** | **"[Name]: all 4,212 photos were safe"** | *"Last backed up 2 hours ago · Newest photo: Oct 18."* (Remote adds *"Checked 2 hours ago."*) |

**Pluralization and media nouns:** When the phone's library contains videos as well as photos (the common case), the
detail line reads *"4,212 photos and videos"* while the short headline can keep *"All 4,212 photos on this phone are
safe"* (or *"All 4,212 photos and videos on this phone are safe"* if the owner prefers strict precision — flagged in
Open Questions). When the phone library is empty (`count == 0`), the headline reads *"No photos on this phone yet"*.

## How it stays honest after deletes and edits

Every mutation to a photo — on the Quark, on the phone, or outside Quark on disk — must move backup status in the
truthful direction without silently re-uploading user deletions or crying wolf over safe edits.

| Event | What changes on disk / DB | Effect on backup status | Automatic re-upload? |
| --- | --- | --- | --- |
| **Delete / move to Trash on Quark** | File moves into `.trash/`; `FinishDelete` synchronously deletes `photo_hashes` and `photo_backup_uploads` rows and bumps `hash_epoch`. | Phone reconciles -> marks `removedOnQuark = true`. Safe count drops by 1; **Free up space** refuses to delete the phone's copy; pending list shows **"Deleted on Quark"**. Other devices immediately see `deletedSinceReport` increment. | **No.** Automatic runs skip `removedOnQuark` so Quark never undoes a user's delete. Explicit **Back up now** re-uploads if desired. |
| **Restore from Trash on Quark** | `trash.Restore` moves file back on disk and immediately re-computes and stores `content_hash` (+ `file_size`, `file_mtime`) via `StoreContentHash` and bumps `hash_epoch`. | Next check finds the hash in `known-hashes`, flips `removedOnQuark` back to `false`, and restores the safe count. | No (already back on Quark). |
| **Move or rename on Quark** (folder or across drives) | `internal/files/files.go` calls `MovePhotoBackupUploads` (re-keying `device_serial`, `rel_path`). `photo_hashes` row is re-keyed or re-hashed with the same `content_hash`. | **Stays safe.** Safe count and hash agreement are unaffected. | No. |
| **Duplicate merge on Quark** (`POST /photos/duplicates/merge`) | `carryPhotoRows` copies `photo_backup_uploads` to the kept copy before trashing the deleted copy. Exact-duplicate merge leaves the kept copy's `content_hash` in `photo_hashes`. | **Stays safe** for exact duplicates. For near-duplicate merges (different bytes), the deleted copy's unique hash is gone -> phone marks it **"Deleted on Quark"**, which is the truth. | No. |
| **Non-destructive metadata edit on Quark** (rotate, date, location, caption, tag, album, favorite, archive, private) | Only DB metadata changes; file bytes on disk are untouched. | **Stays safe.** `content_hash` never changes. | No. |
| **Pixel edit on Quark (`mode=replace`: adjust, crop, markup)** | `EditStore.Save` copies original bytes to `.quark-originals/<name>`, overwrites `relPath` with edited bytes, and **synchronously updates `photo_hashes`**: sets `content_hash` to the new edited SHA-256, `file_size`/`file_mtime` to the edited file, and preserves the pre-edit hash in **`original_content_hash`**. | **Stays safe.** `KnownHashes` matches `content_hash = ANY($1) OR original_content_hash = ANY($1)` (confirming both `relPath` and `.quark-originals/<name>` exist on disk when matching `original_content_hash`). No false "Deleted on Quark" and no duplicate re-upload! | No. |
| **Revert pixel edit on Quark (`POST /photos/edit/revert`)** | `EditStore.Revert` restores `.quark-originals/<name>` back onto `relPath`, removes `.quark-originals/<name>`, sets `photo_hashes.content_hash = original_content_hash`, clears `original_content_hash = NULL`, updates `file_size`/`file_mtime`. | **Stays safe.** Matches `content_hash` directly again. | No. |
| **Pixel edit on Quark (`mode=copy`)** | Writes `"IMG_1234 (edited).jpg"` beside the original; original is untouched. | **Stays safe.** Original's `content_hash` is unchanged. | No. |
| **Edit on the phone** | Asset's `modifiedDateTime` changes on the phone. | Ledger check `entry.modified == asset.modified` fails -> item immediately leaves safe count and queues as **Waiting**. Next backup uploads the new bytes under `keepBoth` (keeping the original untouched on the Quark). *(iOS note below.)* | **Yes** (new version backed up). |
| **Delete on the phone (or Free up space)** | Asset disappears from `listAssets()`. | Both phone `library_count` and `safe_count` drop by 1; Quark copy stays untouched (`photoCount` on the Quark stays accurate). | No. |
| **Deleted or overwritten outside Quark (SMB / local shell)** | File missing or `size`/`mtime` changed on disk. | `KnownHashes` checks `Stat()` + `file_size`/`file_mtime`; on missing or changed file, drops the stale `photo_hashes` row and excludes the hash (re-hashing if modified). Phone sees it is no longer safe. | No automatic re-upload if previously recorded (`removedOnQuark`); shown in pending list. |
| **USB storage drive unplugged** | `vfs.FilesFS(registry, serial)` returns `vfs.ErrNotFound` because serial is offline, **not** because the file was deleted. | `KnownHashes` does **not** delete `photo_hashes` rows for offline drives; instead it returns those hashes in `unavailable` and reports `offlineDrives`. Phone leaves `removedOnQuark` untouched and shows **"Waiting for [Drive] to be plugged in"**. | No. |
| **Shared library access revoked** | Caller leaves the shared library group; `accessutil.Read` becomes false for those paths. | `KnownHashes` excludes hashes the caller can no longer read; `ListBackupDevices` filters `photo_backup_uploads` by readable paths or notes reduced count. Honest: the caller can no longer read those copies. | No automatic re-upload unless user taps **Back up now** (which backs up to their personal home). |

**iOS non-destructive edit nuance:** On iOS, `photo_manager`'s `entity.originFile` returns the unadjusted original
asset even after the person crops or filters a photo in Apple Photos. When `modifiedDateTime` changes,
`PhoneBackupController` re-hashes `originFile`, gets the same SHA-256, confirms it via `known-hashes`, and updates
the ledger's `modified` timestamp without uploading the iOS adjustment. The original bytes remain safely stored on
the Quark, while the iOS edit itself is not copied unless backup also exports rendered adjustments (`entity.file`).
Whether to keep originals-only or also capture iOS rendered edits is recorded in Open Question 3.

### Closing two subtle consistency gaps

1. **Synchronous delete cleanup:** Move `DeletePhotoBackupUploadsUnder` and `DeletePhotoHashesUnder` (plus bumping
   `hash_epoch`) out of the background goroutine in `internal/trash/cleanup.go` into the synchronous delete path
   before returning `200 OK`, keeping only `eventbus` publication asynchronous. Those two SQL `DELETE`s hit indexed
   columns and take < 2 ms, eliminating the stale-read race completely.
2. **Tracking `deletedSinceReport` for remote views:** Add a nullable `reported_at_upload_count BIGINT` (or compare
   the device's `photo_backup_uploads` count at report time against its current count) — even simpler, record
   `server_photo_count_at_report` on `photo_backup_devices` inside `ReportBackupLibrary` from the live
   `COUNT(*)` of `photo_backup_uploads`. Whenever `current_photo_count < server_photo_count_at_report` and no newer
   upload arrived (`last_upload_at <= library_checked_at`), `deletedSinceReport = server_photo_count_at_report -
   current_photo_count` is exact, zero extra tables, and immediately alerts a remote viewer that photos from that
   phone were deleted on the Quark after its last check-in.

## Schema and API shape

Everything builds additively on the existing PostgreSQL tables (`photo_hashes`, `photo_backup_devices`,
`photo_backup_uploads`) and existing `/api/v0/photos/` routes. No old client breaks.

### Database migration (PostgreSQL)

One small additive migration (`110_photo_backup_status.up.sql`, renumbered above `main`'s highest at landing):

```sql
-- 1. Honesty across Quark-side edits and out-of-band overwrites on photo_hashes.
ALTER TABLE photo_hashes
    ADD COLUMN file_size BIGINT,
    ADD COLUMN file_mtime TIMESTAMPTZ,
    ADD COLUMN original_content_hash TEXT;

CREATE INDEX idx_photo_hashes_original_content_hash
    ON photo_hashes (original_content_hash)
    WHERE original_content_hash IS NOT NULL;

-- 2. Unified per-phone status on photo_backup_devices (all new columns nullable / defaulted).
ALTER TABLE photo_backup_devices
    ADD COLUMN label TEXT NOT NULL DEFAULT '',
    ADD COLUMN backup_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN target_serial TEXT NOT NULL DEFAULT '',
    ADD COLUMN library_access TEXT,
    ADD COLUMN safe_count BIGINT,
    ADD COLUMN pending_count BIGINT,
    ADD COLUMN failed_count BIGINT,
    ADD COLUMN waiting_icloud_count BIGINT,
    ADD COLUMN removed_on_quark_count BIGINT,
    ADD COLUMN newest_safe_at TIMESTAMPTZ,
    ADD COLUMN last_finished_at TIMESTAMPTZ,
    ADD COLUMN server_count_at_report BIGINT;

-- 3. Monotonic library hash epoch (one row in existing settings table: 'photos.hashEpoch',
--    or a dedicated sequence). No new table needed: settings already exists.
```

### API routes (all additive)

#### 1. `POST /api/v0/photos/known-hashes`

Request (unchanged):

```json
{
  "hashes": ["e3b0c442..."]
}
```

Response (additive fields; older clients read `known` and ignore the rest):

```json
{
  "known": ["a94a8fe5..."],
  "unavailable": ["7f83b165..."],
  "indexComplete": true,
  "hashEpoch": 4812
}
```

- `known`: hashes present on a mounted drive, outside `.trash/` and `backups/`, readable by the caller, matching
  `content_hash` or `original_content_hash` (with `.quark-originals/` verified present), and passing `file_size` +
  `file_mtime` check when stored.
- `unavailable`: hashes stored in `photo_hashes` for a readable path on a storage device serial that is currently
  unplugged/unmounted. The server keeps their `photo_hashes` rows intact and the phone does not mark them deleted.
- `indexComplete`: `true` when `IndexControl` is neither actively running nor paused with pending files. When
  `false`, the phone still records positive `known` matches but skips marking absent hashes `removedOnQuark`.
- `hashEpoch`: monotonic integer bumped on every photo/video delete, trash, restore, edit, access change, or drive
  mount/unmount.

#### 2. `GET /api/v0/photos/backup-devices` (optional `?clientId=<id>`)

Response (keeps `devices` array with all existing fields; adds `library` summary and per-device status fields):

```json
{
  "library": {
    "totalPhotos": 18420,
    "totalVideos": 614,
    "sharedLibraryEnabled": true,
    "sharedLibraryItems": 6210,
    "indexComplete": true,
    "indexIndexed": 19034,
    "indexTotal": 19034,
    "hashEpoch": 4812,
    "offlineDrives": [],
    "driveBackup": {
      "configured": true,
      "lastRunAt": "2026-10-18T03:00:12Z",
      "stale": false
    }
  },
  "devices": [
    {
      "id": "k9p4x2...",
      "label": "Mom's iPhone",
      "platform": "ios",
      "current": true,
      "backupEnabled": true,
      "targetSerial": "",
      "targetDriveOnline": true,
      "photoCount": 4212,
      "deletedSinceReport": 0,
      "lastUploadAt": "2026-10-18T19:02:11Z",
      "lastFinishedAt": "2026-10-18T19:02:15Z",
      "newestTakenAt": "2026-10-18T18:55:40Z",
      "library": {
        "access": "full",
        "count": 4250,
        "safeCount": 4212,
        "pendingCount": 38,
        "failedCount": 0,
        "waitingICloudCount": 0,
        "removedOnQuarkCount": 0,
        "newestAt": "2026-10-18T19:30:00Z",
        "newestSafeAt": "2026-10-18T18:55:40Z",
        "checkedAt": "2026-10-18T19:31:02Z"
      }
    }
  ]
}
```

#### 3. `PUT /api/v0/photos/backup-devices/{id}`

Called by `PhoneBackupController` at the end of every full run and every verified `checkLibrary()`, and by
`PhotoBackupReporter` on manual uploads. Accepts all existing fields plus the optional new ones (`label`,
`backupEnabled`, `targetSerial`, `lastFinishedAt`, and the extended `library` fields). On write, the server snaps
`server_count_at_report` from the current `COUNT(*)` of `photo_backup_uploads` for this device and publishes an
account-scoped `photo_backup_devices_changed` event (`Audience: [userID]`) on `eventbus` so other open devices
refresh automatically.

#### 4. `POST /api/v0/files/upload-session` & `POST /api/v0/photos/backup-devices/{id}/uploads`

- `POST /api/v0/files/upload-session` gains optional `backupDeviceId` and `backupPlatform` fields. When set, the
  server automatically calls `RecordBackupUploads` inside `uploadSessionChunk` on commit (and on `Existing: true`),
  ignoring any backup-record error so an upload never fails because of status bookkeeping. This means **iOS
  background `URLSession` hand-offs** record server-side provenance the instant they finish, even while the app is
  suspended.
- `POST /api/v0/photos/backup-devices/{id}/uploads` stays unchanged for manual multipart uploads and older clients.
- `DELETE /api/v0/photos/backup-devices/{id}` stays unchanged (forgets the device record; leaves all files intact).

## Cost for large libraries (50,000–100,000 photos & videos)

A family phone with 50,000 photos and videos (or 100,000 across two phones) exposes concrete bottlenecks in the
shipped code. Here is the measured/calculated cost before and after the optimizations in this design:

| Operation (50,000-item library) | Shipped `origin/main` | After this design |
| --- | --- | --- |
| **`POST /photos/known-hashes` SQL** | **50,000 individual `SELECT`s** (N+1 loop in `KnownHashes`, 1,000/batch) — ~15–30 s on a Pi/HDD | **50 batched `SELECT ... WHERE content_hash = ANY($1::text[]) OR original_content_hash = ANY($1::text[])` queries** (1 per 1,000-hash batch, hitting both partial B-tree indexes) — ~50–150 ms total DB time |
| **Routine page open / Photos banner mount** | Re-sends all 50,000 hashes (50 HTTP requests, ~3.2 MB JSON, 50k `stat()`s) on every open of `PhoneBackupPage`, `PhoneBackupPendingPage`, or `PhoneBackupPendingLine` | **1 lightweight `GET /photos/backup-devices` (~1 KB)** checking `hashEpoch`. If `hashEpoch` matches the phone's `lastVerifiedEpoch` and last check is < 24 h old, **0 hashes sent**. Full 50-batch sweep runs only when `hashEpoch` changed, on manual pull-to-refresh, or once per 24 h |
| **Disk `stat()` + size/mtime check during full sweep** | 50,000 `fsys.Stat()` calls (existence only) | Same `fsys.Stat()` syscall already returns `Size` and `ModTime` for free; deduplicated by path per request; runs only on epoch change or daily sweep (~0.5–2 s warm cache) |
| **Phone library listing (`listAssets`)** | 100 paged `photo_manager` calls (500/page, ~1.5–8 s) on every `checkLibrary()` | Fast pre-check via `assetCountAsync` + newest 1 item (< 20 ms) for the Photos banner; full paged scan runs when count/newest changed, on a backup run, or on pull-to-refresh |
| **Initial backup file export + hash** | `_hash` opens/exports asset, hashes, deletes temp copy; `_uploadAsset` opens/exports the **same asset a second time** before uploading (2× flash I/O for 50k items) | Keep `known-hashes` batch size at 1,000 for ledger reconciliation, and use a smaller streaming upload batch (e.g. 64 items) or retain the opened temp copy across `_settle` for un-matched assets in that batch (bounded by disk cap, e.g. 256 MiB) so assets are exported once |
| **Phone local JSONL ledger (`FilePhoneBackupLedger`)** | Append-only forever, no compaction; 50k items + daily runs/flips grow past 50–100 MB and parse line-by-line into RAM on startup | Compact atomically (write live entries + failures + last run to `.tmp`, flush, rename) whenever total lines exceed `2 × liveEntries` (minimum 1,000 lines). Bounds a 50k-item ledger to **~10–12 MB on disk** (~200 bytes/entry) and **~15–20 MB in RAM** |
| **`GET /photos/backup-devices` SQL** | `1 + 2*D` queries (fine for 2–5 devices, does not carry `library` totals) | 1 grouped query over `photo_backup_devices` + `photo_backup_uploads` + `photo_hashes` plus 1 cached/indexed library count query (< 5 ms) |
| **Extra PostgreSQL storage** | `photo_hashes`: ~150 B/row; `photo_backup_uploads`: ~80 B/row | Adding 3 nullable/small columns on `photo_hashes` (`file_size`, `file_mtime`, `original_content_hash`, partial index only for edited photos) adds ~24 B/row (~1.2 MB per 50,000 photos) |

**Memory ceiling on the server:** Each `known-hashes` batch processes at most 1,000 64-byte strings (~64 KiB input)
and streams rows into a small map (~200 KiB peak), staying flat regardless of total library size.

## Follow-up build tickets

Ordered in landing sequence; each ticket is one reviewable PR. Backend API changes land ahead of the Flutter PRs
that consume them, and `docs/swagger/` is regenerated per backend PR.

1. **`photos: batch known-hashes SQL, track file size/mtime and offline drives, and add hash epoch`** — **Size: M.**
   **Difficulty: standard (PostgreSQL migration, batched `ANY($1)` query, and offline-drive handling).**
   Add migration `110_photo_backup_status` (the `photo_hashes` columns `file_size`, `file_mtime`,
   `original_content_hash` + partial index, and the new `photo_backup_devices` columns). Replace the N+1
   `ListPhotosByContentHash` loop in `internal/photos/duplicates_backup.go` with one batched PostgreSQL query
   matching `content_hash = ANY($1) OR original_content_hash = ANY($1)`. Populate `file_size`/`file_mtime` in
   `StoreContentHash` and `StorePhotoHashes`, validate them in `KnownHashes`, return `unavailable` instead of
   deleting rows for unplugged USB drives, and expose `indexComplete` + `hashEpoch` in `POST /api/v0/photos/known-hashes`.
   Paths: `internal/db/migrations/`, `sql/queries/photo_hashes.sql`, `internal/photos/duplicates_backup.go`,
   `internal/photos/handlers_backup.go`, `internal/photos/routes.go`, `docs/swagger/`, and Go unit/integration tests.

2. **`photos: keep backup status honest across Quark edits, synchronous deletes, trash restores, and duplicate merges`** — **Size: M.**
   **Difficulty: hard (cross-package invariants across `edit.go`, `trash/`, and `duplicates_backup.go`).**
   Update `EditStore.Save` and `EditStore.Revert` (`internal/photos/edit.go`, `handlers_editing.go`) to preserve
   `original_content_hash` and synchronously update `content_hash`, `file_size`, and `file_mtime` in `photo_hashes`;
   verify `.quark-originals/` existence when `KnownHashes` matches via `original_content_hash`. Make
   `DeletePhotoBackupUploadsUnder` and `DeletePhotoHashesUnder` synchronous in `trash.FinishDelete`
   (`internal/trash/cleanup.go`), re-index restored images/videos in `trash.Restore` (`internal/trash/trash.go`),
   carry `photo_backup_uploads` in `carryPhotoRows` (`internal/photos/duplicates_backup.go`), and bump `hashEpoch`
   on every mutation. Stacked on Ticket 1.

3. **`photos: extend backup-devices API with per-phone snapshot, library summary, and upload-session tagging`** — **Size: M.**
   **Difficulty: standard (additive handler/query updates, eventbus audience event, and upload-session hook).**
   Extend `GET` and `PUT /api/v0/photos/backup-devices` (`internal/photos/handlers_backup.go`, `duplicates_backup.go`,
   `sql/queries/photo_backup.sql`) with `label`, `backupEnabled`, `targetSerial`, `targetDriveOnline`,
   `deletedSinceReport`, extended `library` counts/access, and the top-level `library` summary (including
   `offlineDrives`, `indexComplete`, `hashEpoch`, and drive backup summary). Publish account-scoped
   `photo_backup_devices_changed` on `eventbus`. Add optional `backupDeviceId` / `backupPlatform` to
   `POST /api/v0/files/upload-session` (`internal/files/handlers_transfer.go`, `upload.go`) so resumable uploads and
   iOS background hand-offs record into `photo_backup_uploads` on commit without failing uploads. Stacked on Ticket 1.

4. **`mobile: wire PhoneBackupController to backup-devices, epoch-gated reconciliation, and ledger compaction`** — **Size: M.**
   **Difficulty: hard (stateful backup controller, offline/epoch edge cases, and atomic ledger compaction).**
   Have `PhoneBackupController` pass `backupDeviceId` / `backupPlatform` on upload sessions and report its reconciled
   per-phone summary (`label` from `phoneName`, `access`, `safeCount`, `pendingCount`, `failedCount`,
   `waitingICloudCount`, `removedOnQuarkCount`, `newestSafeAt`, `lastFinishedAt`) to
   `PUT /api/v0/photos/backup-devices/{id}` after every run and verified `checkLibrary()`. Handle `unavailable`
   hashes and `indexComplete == false` from `POST /api/v0/photos/known-hashes` without marking items deleted. Gate
   routine `checkLibrary()` full-ledger reconciliation on `hashEpoch` (with a 24 h safety sweep and manual bypass),
   add fast `assetCountAsync` + newest pre-check for the Photos banner, and add atomic compaction to
   `FilePhoneBackupLedger`. Update `PhotoBackupService` and `PhotoHashesService` models. Stacked on Tickets 1 and 3.

5. **`frontend: pure backup verdict logic and unified quark_widgets status cards`** — **Size: M.**
   **Difficulty: standard (table-driven honesty rules, plain-words copy, and decoupled package widgets).**
   Replace `lib/utils/photo_backup_status.dart` with the unified 13-state verdict function (7-day staleness threshold
   matching `PhoneBackupConfig.catchUpAfter`, plain words *"All 4,212 photos on this phone are safe"* / *"38 not
   yet"*, limited-access / offline / unplugged-drive / remote-deletion honesty rules) with comprehensive table-driven
   tests. Update `packages/quark_widgets` (`BackupDeviceCard`, `PhoneBackupSummary`, new `PhotoLibraryBackupCard`)
   with widget tests at 360×640 and 1280×800, widget gallery entries, and regenerated `docs.g.dart`. Independent of
   Ticket 4 (can land in parallel).

6. **`frontend: unify /photos/backup and /photos/phone-backup into one Backup status screen`** — **Size: M.**
   **Difficulty: standard (page unification, routing alias, live event refresh, and user journey updates).**
   Combine `PhotoBackupPage` and `PhoneBackupPage` into one Backup status screen at `/photos/backup` (keeping
   `/photos/phone-backup` as a route alias and `/photos/phone-backup/pending` as the thumbnail drill-down), showing
   the Library summary card, This phone (live `PhoneBackupController` state + pending row + failures/retry), and
   Your other devices (`PhotoBackupController` subscribed to `photo_backup_devices_changed`). Update
   `PhoneBackupStatusLine` and `PhoneBackupPendingLine` copy to match the table above, fix `readDevicePhotoLibrary`
   to distinguish `full`/`limited`/`denied` and include videos, and update `docs/user-journeys/photos.md`. Stacked
   on Tickets 4 and 5.

7. **`mobile: avoid double asset export during initial phone backup`** — **Size: S.**
   **Difficulty: standard (bounded temp-file lifecycle in `PhoneBackupController` and `PhoneBackupLibrary`).**
   Avoid calling `_openAsset` twice per unbacked-up file between `_hash` and `_uploadAsset` in
   `lib/controllers/phone_backup_controller.dart` by using smaller upload batches (64 items, bounded temp cache cap)
   so large initial backups do not export every photo and video twice from PhotoKit/MediaStore. Independent of
   Tickets 5 and 6; stacked on Ticket 4.

## Open questions for the owner

1. **Unify `/photos/backup` and `/photos/phone-backup` into one screen?** Confirm retiring the separate
   manual-only `/photos/backup` layout so there is one **Backup status** screen (This phone + Your other devices +
   Library summary), with `/photos/phone-backup/pending` remaining the thumbnail drill-down for items not yet on
   the Quark.
2. **Count Quark-edited photos as safe via `original_content_hash`?** Confirm that editing a backed-up photo on
   the Quark (`mode=replace`, which keeps the original in `.quark-originals/`) should keep counting as **safe** on
   the phone rather than flagging "Deleted on Quark" and prompting a duplicate re-upload.
3. **iOS non-destructive edits in Apple Photos:** Today `photo_manager`'s `originFile` backs up the unadjusted
   original bytes. Confirm whether phone backup should stay originals-only (simpler, matches `#285`) or add a later
   ticket to also back up the rendered adjusted copy when a photo is edited in Apple Photos.
4. **7-day staleness threshold and bell notifications:** Confirm unifying `PhotoBackupConfig.staleAfter` (30 days)
   down to **7 days** (matching `PhoneBackupConfig.catchUpAfter`), and decide whether a phone overdue for 7+ days
   should stay in-app only or also raise a quiet bell notification beside `backup_due` / `backup_stale`.
5. **What admins see for other household members:** The proposal keeps backup status strictly per account (admins
   see only their own phones). Should admins also get an optional household health summary (each person's phone
   names, last backup time, and safe/pending counts — no photos or filenames)?
6. **Second ring of safety (Quark drive backup line):** Confirm showing a one-line Quark drive backup status
   (linking to Settings > Storage for admins) on the Library summary card, or keeping phone backup and drive
   snapshot backup completely separate.
7. **Copy wording for mixed photo + video libraries:** Confirm whether the headline should say *"All 4,212 photos
   on this phone are safe"* when only photos exist and *"All 4,212 photos and videos on this phone are safe"* when
   videos are present, or always use the shorter *"photos"* in the headline and *"photos and videos"* in the detail
   row underneath.
8. **Trashed photos count as not safe:** Confirm that a photo in the Quark's Trash continues to count as **not
   safe** (so Free up space never removes the phone's copy while the Quark copy is in auto-expiring Trash).

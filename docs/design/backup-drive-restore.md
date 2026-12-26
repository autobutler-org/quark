# Opening a backup drive on a replacement Quark

<!-- cspell:ignore aple authutil bundleutil deviceutil hotplug keypair mountpoint nixos scrypt settingsutil setval statfs storageutil tailscaled udisks2 unopenable -->

**Status: Proposed** ([#5226](https://github.com/autobutler-org/quark/issues/5226), parent [#517](https://github.com/autobutler-org/quark/issues/517), companion to [Household handover](household-handover.md) [#4449](https://github.com/autobutler-org/quark/issues/4449) and [Off-site backup](offsite-backup.md) [#4448](https://github.com/autobutler-org/quark/issues/4448)). This needs sign-off from Brandon and James. Nothing new in this design is built yet; this pull request adds the design document only and changes no app code.

## The problem

Today, a Quark backup drive covers a failed data drive or an accidentally deleted file. It does **not** cover losing the Quark itself — hardware failure, fire, flood, or theft — which is what most families expect a backup to cover.

Two things on `origin/main` tie every backup drive to the one Quark that wrote it:

1. **The repository key lives only on the old Quark.** Each backup drive holds one encrypted [restic](https://restic.net) repository at `backups/restic`. Its password lives only in `<DataDir>/restic.key` (`EnsurePasswordFile`, `pkg/backup/restic.go:262`), is never included in a snapshot or `quark bundle export`, and is never shown to anyone. If the old Quark is gone, every file and database row on the backup drive is unreadable.
2. **The database dump is bound to the old Quark's secret.** Every snapshot stores a full `pg_dump` (`postgres_backup.dump`) beside an HMAC file (`postgres_backup.dump.mac`) keyed from `settings.authSaltSecret` (`pkg/backup/db_backup.go:313`). A replacement Quark starts with a fresh `authSaltSecret` and refuses the dump (`ErrBackupNotFromThisQuark`). In addition, only partial subsystem restores (`RestoreChat`, `RestoreVault`, `RestoreLibrary`) have HTTP routes; nothing restores a full database from a backup drive.

Meanwhile, the Storage page's **Why two backup drives?** sheet currently tells families that a fire or theft at home *"leaves the drive you keep somewhere else."* Until this design ships, that claim over-promises.

Three rules hold throughout this design, matching [Household handover](household-handover.md):

- **Nothing is held in escrow by Autobutler or anyone else, and no secret leaves the house.**
- **A backup drive is never written to or overwritten by accident.** A replacement Quark treats any backup drive from another Quark as read-only until the person explicitly confirms what to do.
- **The steps on screen work for an older, non-technical person** unboxing a replacement Quark with a backup drive and a sealed envelope.

## The answer in short

1. **Automatic, read-only recognition.** When a backup drive is plugged into a brand-new Quark, the Quark detects `quark/data/files/backups/restic/config` (plus a small non-secret `backups/quark-backup.json` hint beside it), mounts the drive **read-only**, and offers **Restore from this backup drive** right on the welcome screen.
2. **One 16-word Household Backup Key per Quark.** Alongside the Quark's unattended `restic.key`, every backup drive gets a second restic key slot unlocked by a 16-word **Backup Key** drawn from Quark's existing 256-word list (128 bits of entropy). The admin writes it down once by hand and keeps it in a sealed envelope **apart from the household sheet** and **separate from personal account recovery phrases**.
3. **Validate read-only, commit the database once, then copy files safely.** Using strictly `--no-lock` read-only restic calls, the replacement Quark checks the Backup Key, verifies the database dump's self-consistent MAC and schema version, checks free disk space, and shows a plain summary before writing a single byte. Once confirmed, it restores the database in one transaction (clearing stale sessions and jobs and pausing backup schedules), immediately redirects to the normal Sign-in screen (where existing passwords and **Forgot password** recovery phrases work as before), and copies the files in the background as a durable, resumable, non-overwriting job.
4. **Honest boundaries.** Photos, files, kept edit originals, avatars, accounts, vaults, E2EE chat messages, albums, favorites, calendars, books, music, and settings come back. Machine-bound TLS certificates, remote access pairing, `trash/`, `.quark-versions`, anonymous poll voter tags, and (until a follow-up ticket adds them) `chat-attachments/` do not.
5. **Honest copy right away.** Before the full build lands, a small first ticket updates the Storage page copy so Quark never implies a backup drive can survive a lost Quark until Backup Keys are live.

## What exists today on `origin/main`

All paths and behaviors below were verified against `origin/main`:

| Area | Current behavior on `origin/main` | Where it lives |
| --- | --- | --- |
| Restic repository & key | Encrypted repository at `<filesDir>/backups/restic` (`ResticRepoDir`). Single key slot: 32 random bytes in `<DataDir>/restic.key` (`0600`), overridable via `QUARK_RESTIC_PASSWORD_FILE`. | `pkg/backup/restic.go:32,262,360` |
| Snapshot contents | Archives every data drive's `files/` directory (including `.quark-originals` and `.quark-avatars`; excluding `<root>/backups`, `.quark-versions`, `.quark-gdrive-checkpoint.jsonl`) plus `postgres_backup.dump` and `postgres_backup.dump.mac` in one restic snapshot tagged `quark-backup`, `run:<name>`, and `meta:<base64url JSON>`. | `pkg/backup/restic.go:373-407`, `pkg/backup/snapshot.go`, `docs/architecture/backup.md` |
| Drive layout & USB auto-mount | `PickPartition` mounts the largest partition with a readable filesystem (`exfat`, `ext4`, etc.; skips Windows reserved partitions). `AutoMountDevice` mounts read-write via `udisks2` and calls `InitializeDeviceDataDir`, creating `<mountPoint>/quark/data/files`. Drive roles live only in PostgreSQL `device_roles` keyed by USB serial. | `pkg/util/storageutil/partition.go:32`, `auto_mount.go:20`, `dir.go:74`, `storageutil.go:482`, `udisks2.go:171`, `pkg/util/deviceutil/set_role.go:52` |
| Dump binding & partial restores | `postgres_backup.dump.mac` is `HMAC-SHA256(HKDF(authSaltSecret, "quark snapshot backup binding v1"), "postgres_backup.dump\x00" \|\| bytes)`. `RestoreChat`, `RestoreVault`, and `RestoreLibrary` require the `snapshot-backup` role and refuse dumps bound to another Quark (`ErrBackupNotFromThisQuark`). | `pkg/backup/db_backup.go:270-395`, `pkg/backup/vault_restore.go`, `pkg/backup/postgres_backup.go` |
| Full DB import & migrations | `db.ImportDatabase` fills an uninitialized PostgreSQL database (`db.RequireUninitialized`, 0 rows in `users`) in one transaction via `pg_restore --single-transaction` and then runs forward migrations (`migratePostgres`). Current highest migration is `117`. On startup, `runMigrationsOnConn` logs a warning and continues if `maxApplied > latestVersion` (for N / N+1 rolling upgrades). | `internal/db/bundle.go:115,187`, `internal/db/migrate.go:169,270` |
| File restore & schedules | `RestoreFiles` runs as a durable `snapshot-restore` job and copies files with `IfNoneMatch: "*"` (never overwrites existing files). `StartDueBackups` runs every 15 minutes and on `OnDevicesChanged`, and `expireOldRuns` prunes old snapshots after each completed backup. | `pkg/backup/restore_files.go`, `pkg/backup/schedule.go:236`, `pkg/backup/snapshot.go:180` |
| First-boot setup & household sheet | Before setup completes, `requireAuth` allows `/api/` requests; `SetupPage` runs a 3-step wizard (Create account, Recovery phrase, Theme + Name). The printable household sheet (#5224) intentionally omits all secrets and does not promise that a backup drive can replace the Quark. | `internal/server/middleware/middleware.go`, `lib/pages/setup_page.dart`, `lib/utils/household_sheet_document.dart` |
| Storage explainer copy | `DataProtectionExplainerSheet` currently claims *"A fire or theft at home leaves the drive you keep somewhere else."* | `packages/quark_widgets/lib/src/system/data_protection_explainer_sheet.dart:138` |
| Off-site backup design (#4448) | Proposed design in [`docs/design/offsite-backup.md`](offsite-backup.md) (#5371) specifies rotated away USB drives, opt-in BYO S3/B2, and friend's-Quark targets using the same two-slot `restic` repository and 16-word Household Backup Recovery Key, relying on #5226 for replacement-Quark USB restore. | `docs/design/offsite-backup.md` |

### Critical hazards found in `origin/main`

Auditing the backup and mount code surfaced three subtle ways a naive replacement restore could damage a backup drive or break mid-flight:

1. **Auto-mount writes to newly plugged-in drives.** `watchUsbDevices` (`internal/server/server.go:835`) calls `AutoMountDevice`, which mounts every USB partition read-write via `udisks2` and runs `InitializeDeviceDataDir`. Plugging a backup drive into a brand-new Quark should never mount it read-write or touch its filesystem before the person confirms.
2. **The database dump captures the live backup job.** `stageDatabaseDump` runs *while* the `snapshot-backup` job in PostgreSQL `jobs` is in state `RUNNING`. If a replacement Quark restores `postgres_backup.dump` without clearing `jobs`, the job runner immediately recovers that "interrupted" job and tries to **back up the empty replacement Quark onto the backup drive**.
3. **Restored backup schedules wake up immediately.** `postgres_backup.dump` contains `device_roles` (naming the backup drive as `snapshot-backup`) and `settings` (carrying `backupSchedule:<serial>`). Because time has passed since the backup, `StartDueBackups` wakes up on the next `OnDevicesChanged` or 15-minute tick, starts a scheduled backup of the half-restored Quark onto the backup drive, and then runs `expireOldRuns` (`restic forget --prune`).

Section 4 closes all three hazards directly.

## 1. How a replacement Quark recognizes a backup drive

Quark does not format USB drives itself (JN-SD-013); a backup drive is any ordinary USB drive formatted with a readable filesystem (`exfat`, `ext4`, etc.) where Quark previously created `<mountPoint>/quark/data/files/backups/restic/`. Because `device_roles` lives only in the dead Quark's database, a replacement Quark has no prior record of the drive's serial number and must identify it from the drive itself.

### Detection markers

When a USB drive is attached to an uninitialized Quark (or scanned by the storage detector on any Quark), Quark checks the largest readable partition chosen by `PickPartition` (`pkg/util/storageutil/partition.go:32`) for:

1. **Authoritative restic marker:** `<mountPoint>/quark/data/files/backups/restic/config` exists alongside `keys/` and `snapshots/` directories. Any drive with these is a Quark restic backup drive, including drives created before this feature ships.
2. **Optional non-secret descriptor (`backups/quark-backup.json`):** Written beside `restic/` — **never inside `backups/restic/`**, so `restic check` never sees foreign files — and updated atomically after every backup and key-slot change.

```text
<mountPoint>/
  quark/
    data/
      files/
        backups/
          quark-backup.json     # tiny non-secret hint (new; sibling of restic/)
          restic/
            config
            data/
            index/
            keys/               # slot 1: Quark's restic.key; slot 2: Household Backup Key
            snapshots/
```

**What `backups/quark-backup.json` holds (strictly non-secret):**

```json
{
  "formatVersion": 1,
  "quarkId": "8f3c-2a19",
  "minSchemaVersion": 117,
  "quarkVersion": "0.14.0",
  "lastBackupAt": "2026-11-08T07:10:00Z",
  "hasBackupKey": true,
  "backupKeySlotId": "a1b2c3d4"
}
```

**Privacy rule for stolen drives (#4448):** `backups/quark-backup.json` **never** stores the household's Quark name, usernames, email addresses, file names, file counts, or any key material. The Quark ID is an opaque short fingerprint (already safe to print on the household sheet), and the last-backup timestamp is already visible from file modification times inside `backups/restic/snapshots/`. Everything personal (Quark name, admin usernames, drive labels, exact sizes) lives exclusively inside the encrypted restic repository and is displayed **only after** the Backup Key unlocks the drive.

`backups/quark-backup.json` is treated strictly as an **unauthenticated hint** for first-boot UI labeling and early version warnings. Every security and compatibility decision (snapshot list, schema version, dump MAC, backup metadata) is re-verified from inside the authenticated restic repository after unlocking.

### Four kinds of USB drives a fresh Quark may see

| What is on the drive | How the replacement Quark classifies it | First-boot behavior |
| --- | --- | --- |
| `backups/restic/config` + `hasBackupKey: true` (or `>= 2` files in `restic/keys/`) | **Restorable Quark backup drive** | Mount read-only; offer **Restore from this backup drive** on the welcome screen (showing the last-backup date if `quark-backup.json` is present). |
| `backups/restic/config` + `hasBackupKey: false` (or exactly 1 file in `restic/keys/` and no descriptor) | **Backup drive without a Backup Key** (made before this feature shipped) | Mount read-only; still show it so the person isn't confused, and explain honestly that it has no Backup Key slot (while still allowing an advanced fallback if they happen to have the old `restic.key`). |
| No `backups/restic/config`, but `backups/<run>/backup_manifest.json` or root `backup_manifest.json` | **Pre-#4686 legacy folder backup** | Mount read-only; tell the person plainly that this older backup format cannot restore a whole Quark automatically, and that its files can still be copied off with a computer. |
| None of the above (empty drive, camera card, ordinary USB stick) | **Not a backup drive** | Ignored by the restore prompt; normal first-boot setup proceeds untouched. |

USB hotplug (`watchUsbDevices`) runs during first boot as well: if a person turns on the replacement Quark first and plugs the backup drive in a minute later, the welcome screen updates automatically to show the backup drive without needing a reboot or page refresh.

## 2. What the person must provide, and how it is checked

### Decision: one 16-word Household Backup Key per Quark

**Recommendation:** Every Quark generates one **16-word Backup Key** — 16 random words from Quark's existing 256-word BIP39 subset (`pkg/util/authutil/wordlist.go`, 1 byte per word = **128 bits of entropy**) — and adds it as a **second restic key slot** (`restic key add`) on every backup drive beside `<DataDir>/restic.key`.

Why a dedicated Household Backup Key fits Quark better than reusing a personal account credential:

| Property | Dedicated 16-word Backup Key (Recommended) | Each admin's 16-word personal recovery phrase (Alternative B) | Admin's login password / `authKey` (Rejected) |
| --- | --- | --- | --- |
| **Protects personal vaults & private chats (#2633)** | **Yes.** Opening the backup drive restores encrypted vaults/chats without revealing anyone's personal recovery phrase. A second admin or helpful relative can restore the hardware without opening the first admin's personal vault envelope. | **Coupled.** Handing someone the phrase to replace a dead Quark also hands them full takeover of that admin's personal vault and private chats. | **No.** Exposes weak passwords and breaks the auth/storage boundary. |
| **Survives off-site drive rotation (#4448)** | **Yes.** Rotating an admin's personal recovery phrase (#5225) or changing passwords never breaks an unplugged drive at a relative's house. | **Fragile.** If an admin rotates their personal recovery phrase and shreds the old paper while Drive B is off-site, Drive B stays locked to the shredded phrase. | **Breaks** on every password change while a drive is away. |
| **Offline brute-force resistance on a stolen drive** | **Strong (128 bits + restic scrypt).** Immune to offline guessing. | **Strong only for 16-word phrases.** Legacy 6-word (48-bit) phrases must be rejected (`docs/chat-security.md`). | **Weak.** 8-character login passwords are guessable offline against a stolen USB drive. |
| **Long-term rescue without Quark software** | **Yes.** Normalized 16 words open `backups/restic` directly with standard open-source `restic` on any computer. | **No.** Needs a Quark-specific Argon2id+HKDF tool to derive the slot password from the phrase + drive salt. | **No.** `authSalt` lives inside the encrypted dump, unavailable before unlock. |
| **Enrolling Backup Drives 2 & 3 automatically** | **Yes.** The live Quark stores the 16-byte seed in `<DataDir>/backup-recovery.key` (`0600`, beside `restic.key`, never in snapshots or DB dumps), so new backup drives get the slot automatically with no re-typing. | Requires storing derived slot keys per admin on the Quark or making every admin re-type their phrase per new drive. | Requires storing raw passwords or `authKey`s (unacceptable). |
| **If the paper is lost while the Quark still works** | **Easy.** Any admin views the 16 words again in **Settings > Storage > Backup key** (after re-entering their login password) and writes a fresh copy without touching off-site drives. | Must rotate the personal recovery phrase, which leaves unplugged off-site drives out of sync. | N/A. |
| **Paper secrets the family keeps** | One sealed **Backup Key** envelope per household (plus personal recovery envelope(s) from `household-handover.md`). | Reuses the personal recovery envelope (one fewer envelope). | None. |

### Why storing `backup-recovery.key` on the live Quark does not weaken security

A natural question is whether storing `<DataDir>/backup-recovery.key` (`0600`, outside `files/`, never copied into any snapshot or `postgres_backup.dump`) weakens the threat model. It does not:

- **The live Quark already holds `restic.key` on disk** (`<DataDir>/restic.key`, `0600`) so scheduled backups (`StartDueBackups`) and scheduled checks (`CheckDueBackups`) can run unattended with nobody signed in. Anyone who compromises the live Quark already has full access to `restic.key` and the unencrypted files on disk.
- **A stolen backup drive still reveals nothing.** Neither `restic.key` nor `backup-recovery.key` ever lands on a backup drive, in a snapshot, or in `postgres_backup.dump`.
- **Vaults and chats stay end-to-end encrypted.** Even someone holding both the Backup Key and the backup drive still cannot open any account's password vault or private chat messages without that account's own login password or personal recovery phrase.

Because `authutil.wordlist` has exactly 256 distinct words, storing 16 random bytes in `backup-recovery.key` maps 1-to-1 to the 16 words. The restic key slot password is the canonical normalized form: the 16 lowercase words joined by single ASCII spaces (`word1 word2 ... word16`). Restic itself derives the slot's encryption key with `scrypt` and a fresh 64-byte random salt per key file.

### Where the Backup Key is kept (and keeping it apart from the household sheet)

Answering question 2 of `#5226`:

- **The printable household sheet (`lib/utils/household_sheet_document.dart`) stays 100% secret-free.** Losing it still costs nothing. It gains one fill-in line — *"Where the sealed Backup Key is kept"* — and never a field for the 16 words themselves.
- **The Backup Key goes by hand on separate paper inside a sealed envelope**, clearly labeled **"Quark Backup Key — opens our backup drives on a new Quark"**, kept in a fireproof box, safe, or with the family's important papers — **physically apart from the household sheet** (and ideally apart from the backup drive kept at a relative's house, so a burglar who takes the drive does not also take the key).
- **Separate from personal recovery envelopes:** A household that keeps an admin's sealed personal recovery phrase (for vault takeover under `household-handover.md`) puts the Backup Key in its own labeled envelope beside it — or inside a second envelope so someone helping replace broken hardware only opens the Backup Key envelope and leaves the personal vault envelope sealed.

### Key rotation and existing backup drives

- **Existing Quarks upgrading:** On first startup after this ships, a Quark with existing `snapshot-backup` drives generates `<DataDir>/backup-recovery.key`, shows an admin banner in **Settings > Storage** (*"Write down your Backup Key so a new Quark can open your backup drives"*), and automatically adds the Backup Key slot (`restic key add`) to every attached backup drive once the admin acknowledges writing it down (and to any away backup drive the next time it is plugged in). Each drive card notes *"Not ready for a new Quark yet — plug in to add your Backup Key"* until its slot is added.
- **Explicit rotation:** If a Backup Key envelope is ever exposed, an admin can tap **Create a new Backup Key** in Settings > Storage (password re-confirmed). Quark adds the new slot and removes the old slot on every attached backup drive immediately, records the new `backupKeySlotId`, and flags any unplugged drive whose last seen `backupKeySlotId` is older (*"Still uses your old Backup Key — plug in to update"*).

### How the replacement Quark checks the Backup Key and the dump's binding

When the person submits the 16 words on the replacement Quark:

1. **Client-side word check (zero server calls).** The app trims whitespace, lowercases, and checks each word against the fixed 256-word list (`lib/utils/recovery_phrase.dart`). Any typo (for example `aple` instead of `apple`) is highlighted immediately in plain words before anything is sent.
2. **Per-IP rate limiting.** The pre-setup inspect/unlock route sits behind `AuthRateLimiter` and progressive lockout backoff so another device on the home Wi-Fi cannot brute-force words.
3. **Read-only restic unlock (`--no-lock`).** The replacement Quark writes the normalized phrase to an ephemeral `0600` temp file in its own `<DataDir>/tmp/` (deleted in a `defer`), sets `RESTIC_PASSWORD_FILE` to that temp file, and runs:
   ```text
   restic snapshots --no-lock --json --tag quark-backup
   ```
   If restic reports a wrong password, the server answers `401` with a plain error and touches nothing.
4. **Read-only dump extraction (`--no-lock`).** On success, the server extracts **only** `postgres_backup.dump` and `postgres_backup.dump.mac` from the chosen snapshot (default: newest complete snapshot) into a private `0700` temp directory via `restic restore <snapshotID> --no-lock --target <tmpDir> --include <dbHostDir>`.
5. **Checking the dump's HMAC binding on a replacement Quark (answering #5226 Q3).**
   - On an **already-set-up Quark**, `RestoreChat`, `RestoreVault`, and `RestoreLibrary` keep their exact existing rule: `checkFileBinding` checks `postgres_backup.dump.mac` against **this live Quark's** `settings.authSaltSecret` and refuses dumps from any other Quark (`ErrBackupNotFromThisQuark`). Nothing weakens partial restores.
   - On an **uninitialized replacement Quark** (`db.RequireUninitialized` passes — zero rows in `users`), there is no existing household `authSaltSecret`. Instead, the server stages `settings`, `users`, and `quark_migrations` from `postgres_backup.dump` into an ephemeral PostgreSQL schema (`quark_replace_check_<random>`, dropped on exit), reads the dump's own `settings.authSaltSecret`, and runs `checkFileBindingWithKey(tmpDir, "postgres_backup.dump", bindingKeyFrom(stagedAuthSaltSecret))`!
   - Why this is cryptographically sound: the dump and its `.mac` came out of a restic repository authenticated by Poly1305-AES under the household's Backup Key, and verifying the self-consistent MAC confirms the dump is a complete, genuine Quark snapshot dump (not a truncated or hand-forged file without its binding).
   - In the same ephemeral staging pass, the server checks:
     - `MAX(version)` in `quark_migrations` against this build's embedded migrations (`<= latestVersion`, refusing newer versions cleanly; see Section 6).
     - That `users` contains at least one active admin account.
     - The Quark's display name (`settings`), the list of active admin usernames, total account count, snapshot date, drives included, and logical byte size vs. available disk space on the replacement Quark.
6. **Admin sign-in right after the 5-second database commit.**
   - Once the person reviews that plain confirmation summary and taps **Restore this Quark**, the replacement Quark commits the database in one transaction (taking a few seconds), installs its fresh `restic.key` and the restored `backup-recovery.key`, enqueues the durable file-restore job, and exits first-boot mode — **immediately locking down `/api/`**.
   - The app sends the person straight to the normal **Sign-in** screen.
   - **Because the full database (including `settings.authSaltSecret`, `users`, `vault_keys`, and `user_chat_keys`) came back intact, every existing account's normal password AND every existing account's 16-word personal recovery phrase (via Forgot password) work immediately with zero password mismatch.**
   - We deliberately do **not** require typing a second admin credential *before* the database commit: anyone holding the backup drive and the 16-word Backup Key already holds the raw restic archive, requiring two 16-word phrases back-to-back adds error-prone friction for an older person, and signing in immediately after the 5-second DB commit reuses Quark's existing, audited `LoginPage` and `RecoverPage` flows instead of duplicating password-reset UI inside first boot.

### Considered alternative: using an admin's personal recovery phrase (Alternative B)

If Brandon and James prefer **zero extra envelopes** over strict separation between hardware restore and personal vaults, the design can instead derive a per-admin restic key slot from each admin's existing 16-word personal recovery phrase:

```text
backupSlotKey = HKDF-SHA256(
  ikm  = Argon2id13(normalize(phrase), installBackupSalt, t=3, m=64 MiB, p=1),
  salt = none,
  info = "quark-backup-drive-unlock-v1"
)
```

where `installBackupSalt` is a fresh random 16-byte salt stored in `settings` and in `backups/quark-backup.json` (never `authSalt`, so no usernames leak and `backupSlotKey` is cryptographically independent of `phraseMaster`, `recoveryKey`, `phraseKey`, and `phraseVaultKey`). The client computes `backupSlotKey` locally so the raw personal phrase never leaves a native app.

We do **not** recommend Alternative B as the primary design because of four real-world costs: (1) rotating a personal recovery phrase (#5225) while an off-site drive is at a relative's house silently strands that drive on the discarded old phrase; (2) asking a spouse or helper to replace a broken Quark requires handing over the admin's personal vault and private-chat recovery phrase; (3) legacy 6-word phrases (48 bits) must be refused; and (4) standard open-source `restic` can no longer open the drive without a Quark-specific derivation tool. Section 10 puts this choice directly to Brandon and James.

## 3. What is restored — and what is not

In plain words for the family: **your photos, your files, your accounts, your albums, your calendars, your books, your music, your encrypted password vaults, and your chat messages all come back from the date of the backup.** Anything added *after* that backup date is not on the drive, and a few device-specific connections (like remote access away from home) have to be turned back on once you sign in.

### Complete inventory

| Data | Restored? | How it comes back / notes |
| --- | --- | --- |
| **Built-in storage files & folders** | **Yes** | Copied from the chosen restic snapshot via a durable `snapshot-restore` job (`IfNoneMatch: "*"`). |
| **USB data drives' files** | **Yes** | If the same USB data drive (same serial) is attached, files go back onto it (skipping files already present). If the old USB drive is gone, files go onto built-in storage or a newly attached replacement USB drive (see Section 6, partial drive set). |
| **Kept photo originals (`.quark-originals`) & profile pictures (`.quark-avatars`)** | **Yes** | Both live inside `files/` (`pkg/util/storageutil/storageutil.go:338,387`) and are archived in every restic snapshot, so **Revert** on edited photos and user avatars keep working. |
| **Accounts, passwords, recovery keys, TOTP, groups, access rules, device passwords** | **Yes** | Restored verbatim from `postgres_backup.dump` along with `settings.authSaltSecret` and `install` ID. Every account keeps its exact `id`, username, password, 2FA, and personal recovery phrase. |
| **Password vaults (`vault_keys`, `vault_items`)** | **Yes (still encrypted)** | Every account's vault opens with its existing login password or existing personal recovery phrase — **no** "backup password vs. new password" split. *Note on vault rollback detection (#5355):* if a phone synced newer vault edits to the old Quark *after* the backup date, that phone will honestly show *"Your vault looks older than it was"* with the backup date so the user can confirm **Keep this version**. |
| **End-to-end encrypted chat (channels, messages, reactions, polls, keys, grants)** | **Yes (still encrypted)** | Every account's `user_chat_keys` and `chat_key_grants` come back under their original account and channel IDs, so chat history unlocks automatically on sign-in. |
| **Albums, favorites, visibility marks, tags, captions, edits, rotations, phone-backup records** | **Yes** | Restored from `postgres_backup.dump`. If a missing USB data drive is mapped onto built-in storage or a new USB drive during replacement restore, rows referencing the old drive's `device_serial` are remapped to the new destination so albums and favorites stay linked to their photos. |
| **Calendars, books & annotations, music library & playlists, feeds, share links, settings** | **Yes** | All live in PostgreSQL and come back in the database restore. |
| **Backup drives' keys (`restic.key` & `backup-recovery.key`)** | **Yes (seamlessly)** | The replacement Quark generates a fresh `<DataDir>/restic.key` and writes the restored 16-word Backup Key into `<DataDir>/backup-recovery.key`. When a **second or off-site backup drive** from the old Quark is plugged in later, the replacement Quark recognizes it, opens it with `backup-recovery.key`, and enrolls its new `restic.key` slot automatically (after confirmation). |
| **Search & hash indexes (`file_index`, `file_content`, `photo_hashes`), thumbnails, transcode cache** | **Rebuilt automatically** | Cleared during database restore and regenerated in the background as files land on disk, matching `quark bundle import` (`docs/architecture/bundle.md`). |
| **Active sessions, pending codes, login lockouts, old jobs, in-flight uploads, connected devices** | **Cleared on purpose** | `sessions`, `auth_pending_codes`, `download_tokens`, `login_guard_records`, `login_guard_known`, `jobs`, `upload_sessions`, `upload_group_reservations`, and `connected_devices` are truncated in the restore transaction. Every device signs in fresh, and the dead Quark's captured `RUNNING` backup job can never fire. |
| **Chat attachment files (`<DataDir>/chat-attachments/`)** | **Not yet** | Today `chat-attachments/` sits beside `files/` (`internal/chat/attachments.go:225`) and is not archived by `SnapshotBackup`. Chat text, reactions, and polls come back, while older attachment files show as unavailable until **Ticket 8** adds `chat-attachments/` to snapshots. **Built in #5444:** a backup now archives them and the replacement restore brings them back; a backup taken before that holds none. |
| **Anonymous poll voter identity (`secrets/chat-poll-voter.key`)** | **No (by design)** | Intentionally never backed up (#3942). Anonymous poll answers come back and still count, but nobody sees their own answer marked `mine` (`docs/chat-security.md`, "Voter tags"). |
| **Trashed items (`trash/`), file versions (`.quark-versions`), Drive checkpoints** | **No (by design)** | `trash/` is a sibling of `files/` (`pkg/util/storageutil/trash.go:84`), and `.quark-versions` and `.quark-gdrive-checkpoint.jsonl` are excluded in `pkg/backup/restic.go:399-400`. |
| **TLS certificate (`certs/server.key`, `server.crt`)** | **No (machine-bound)** | The replacement Quark creates its own certificate. Native apps that pinned the old Quark's self-signed certificate (#2721) will ask the user to accept the replacement Quark's certificate once. |
| **Remote access (Tailscale pairing)** | **No (machine-bound)** | `tailscaled` node state belongs to the old hardware. Home Wi-Fi works right away; an admin turns **Remote access** back on in Settings once signed in (and updates any custom domain CNAME if the MagicDNS name changed). |

## 4. Safety rules: read-only until confirmed, never overwrite

Plugging a family's last surviving backup drive into a replacement Quark is the single highest-stakes moment in the product's life. Every layer enforces read-only handling and refuses destructive accidents.

```mermaid
flowchart TD
    Plug["Backup drive plugged into<br/>uninitialized Quark"] --> MountRO["1. Mount partition READ-ONLY<br/>(udisks2 options='ro'; skip InitializeDeviceDataDir)"]
    MountRO --> Detect{"backups/restic/config<br/>found?"}
    Detect -->|"No"| Normal["Normal first-boot setup<br/>(drive untouched)"]
    Detect -->|"Yes"| Offer["Offer 'Restore from this backup drive'<br/>(drive still read-only)"]
    Offer --> Key["2. User enters 16-word Backup Key<br/>(client 256-word typo check + rate limit)"]
    Key --> List["3. restic snapshots --no-lock<br/>(read-only, zero writes to drive)"]
    List -->|"Wrong key"| Retry["401 plain message;<br/>nothing written"]
    List -->|"OK"| Stage["4. Extract postgres_backup.dump + .mac<br/>(--no-lock to 0700 temp dir)"]
    Stage --> Validate{"Self-MAC valid?<br/>Schema version supported?<br/>Free space sufficient?<br/>Still 0 users?"}
    Validate -->|"No"| Refuse["Refuse with plain guidance<br/>(e.g. 'Update this Quark first');<br/>delete temp dir; 0 users remain"]
    Validate -->|"Yes"| Confirm["5. Show plain summary<br/>(Quark name, date, size, admins)<br/>Wait for explicit confirmation"]
    Confirm -->|"Cancel"| Cancel["Delete temp dir;<br/>Quark stays uninitialized;<br/>drive untouched"]
    Confirm -->|"Restore this Quark"| Commit["6. One DB transaction:<br/>LOCK users EXCLUSIVE -> check 0 users<br/>-> pg_restore -> migrate forward<br/>-> clear sessions/jobs/lockouts<br/>-> pause backupSchedule:*<br/>-> write restic.key + backup-recovery.key<br/>-> enqueue durable snapshot-restore job"]
    Commit --> SignIn["7. Redirect to normal Sign-in<br/>(API locked down; drive STILL read-only)"]
    SignIn --> Copy["8. Durable file restore copies files<br/>(--no-lock, IfNoneMatch='*', resumable)"]
    Copy --> Done["9. Restore finished:<br/>Eject safely OR explicit<br/>'Resume backups onto this drive'<br/>(remount RW + enroll new restic.key)"]
```

### The seven safety invariants

1. **OS-level read-only mount on uninitialized Quarks and foreign backup drives.** `udisksClient` (`pkg/util/storageutil/udisks2.go:171`) gains `MountReadOnly(ctx)` passing `"options": "ro"` to udisks2 `Filesystem.Mount`. On an uninitialized Quark (0 users), `watchUsbDevices` / `AutoMountDevice` mounts **every** newly attached USB drive read-only and skips `InitializeDeviceDataDir`. On an already-set-up Quark, if an attached drive not already known as this Quark's `snapshot-backup` drive contains `backups/restic/config` that does not open with this Quark's `restic.key`, Quark keeps it read-only (or refuses all backup writes) so plugging in a friend's or old Quark's backup drive can never alter it.
2. **Strictly `--no-lock` restic commands throughout restore.** Every restic call during detection, unlock, dump extraction, and replacement file restore passes `--no-lock` (`restic snapshots --no-lock`, `restic restore --no-lock`). Restic never attempts to create a file in `backups/restic/locks/`, so restore succeeds cleanly on a `mount -o ro` volume and stays zero-write even in environments where the drive was pre-mounted read-write (containers, macOS dev).
3. **Foreign-repository refusal on live Quarks.** Even on an already-set-up Quark, `SetRole(snapshot-backup)`, `ExecResticRunner.Init`, `SnapshotBackup`, and `ForgetExpired` check whether `backups/restic/config` already exists and cannot be opened with this Quark's `restic.key` (or `backup-recovery.key`). If so, they refuse immediately with a plain error: *"This drive already holds backups from another Quark. Nothing on it was changed."* A drive's existing backup repository is never re-initialized, overwritten, or pruned by another Quark.
4. **Uninitialized-only gate.** Every pre-setup restore endpoint checks `db.RequireUninitialized` (`internal/db/bundle.go:187`) before doing work and again inside the commit transaction under `LOCK TABLE users IN EXCLUSIVE MODE`. Once any account exists, every pre-setup restore route returns `409 Conflict` and changes nothing. There is never a silent merge into an existing household.
5. **Validate everything before committing anything.** MAC self-consistency, PostgreSQL migration version (`<= latestVersion`), presence of an active admin account, and free disk space are all verified in a temp directory and ephemeral staging schema *before* touching the live tables or built-in files. Any failure or cancellation deletes the temp files, drops the staging schema, leaves `users` empty, and leaves the backup drive untouched.
6. **Sanitize `jobs` and pause `backupSchedule:*` inside the commit transaction.** Inside the same transaction that commits `pg_restore`, the server:
   - truncates `jobs`, `sessions`, `auth_pending_codes`, `download_tokens`, `login_guard_records`, `login_guard_known`, `upload_sessions`, `upload_group_reservations`, `connected_devices`, `file_index`, and `file_content`;
   - sets `pausedByRestore: true` on every `backupSchedule:<serial>` settings row (so `StartDueBackups` skips every drive until the replacement file-restore job finishes and an admin explicitly resumes backups);
   - records a `replacementRestorePending` marker naming the restore drive's serial so `CheckDueBackups`, `StartDueBackups`, and `DeleteRun` refuse to touch that drive while the restore runs.
7. **Resumable, non-overwriting file restore, and explicit drive adoption.** The file copy reuses `RestoreFiles` (`IfNoneMatch: "*"`, never overwrites files already copied) inside a durable `snapshot-restore` job. If the power blinks or the USB cable gets bumped at 60%, plugging the drive back in resumes cleanly from 60%. Even after the copy reaches 100%, the backup drive remains read-only and its schedule stays paused until the admin taps **Eject safely** or explicitly taps **Resume backups onto this drive** (which remounts the drive read-write, uses `backup-recovery.key` to add the replacement Quark's new `restic.key` slot, and unpauses its schedule).

## 5. The plain steps on screen

This flow is written for an older, non-technical family member who has just plugged a replacement Quark into the wall and router, plugged in the newest backup drive, and opened Quark on a phone, tablet, or computer on the home Wi-Fi. No technical words (`restic`, `PostgreSQL`, `repository`, `schema`, `MAC`) appear on any screen.

### Screen 1 — Welcome (backup drive spotted)

Instead of dropping straight into "Create your first account", the welcome screen shows a calm card at the top:

> **We found a backup drive**
> **Backup A** · Last backed up November 8, 2026
>
> You can copy your family's photos, files, and accounts from this drive onto this new Quark. Nothing on the backup drive will be changed or erased.
>
> **[ Restore from this backup drive ]**
>
> *Or: Set up as a brand-new Quark instead*

If the person unplugs the drive or taps **Set up as a brand-new Quark instead**, the normal 3-step `SetupPage` runs and the backup drive is left completely alone.

### Screen 2 — Enter the Backup Key

> **Enter your 16-word Backup Key**
>
> Open the sealed envelope labeled **Backup Key** and type the 16 words in order, with a space between each word.
>
> *(Calm multi-line text box or 16 numbered word boxes. As each word is typed, any word not on Quark's 256-word list gets a gentle underline: "‘aple’ is not a Quark key word — check the spelling.")*
>
> This is the **Backup Key** from your backup envelope — not your account password.
>
> **[ Unlock backup ]**   `Back`

### Screen 3 — Check this backup before restoring

Shown only after the Backup Key unlocks the drive and the Quark finishes its 2–5 second read-only check:

> **Ready to restore your Quark**
>
> - **Quark:** Smith Family Quark
> - **Backup date:** November 8, 2026 at 7:10 AM *(if more than one backup is on the drive: quiet **Choose an earlier backup** menu)*
> - **What will come back:** Built-in storage (184 GB), 3 accounts (admins: `alice`, `bob`), albums, calendars, books, music, chat messages, and saved vaults
> - **Your backup drive stays safe:** This drive will only be read. Nothing on it will be changed or deleted.
>
> *(If the old Quark also backed up a separate USB drive that is not plugged in right now, one clear card appears here: "This backup also holds **Photos (420 GB)** from a drive that is not plugged in. We can copy those photos onto this Quark's built-in storage, or you can plug in an extra USB drive now." — with plain radio choices.)*
>
> **[ Restore this Quark ]**   `Cancel`

### Screen 4 — Restoring accounts (a few seconds)

> **Bringing your Quark back…**
> Restoring your accounts, albums, and settings. This takes a few seconds.

No buttons to click; once the database transaction commits, the screen advances automatically.

### Screen 5 — Sign in

The normal Quark **Sign in** page opens with a green banner at the top:

> **Your Quark is back.**
> Your photos and files are now copying in the background. Sign in with your own account to watch the progress.
> *If nobody can sign in, tap **Forgot password** below and use the sealed **Recovery phrase** envelope.*

- **Second adult / anyone who knows their password:** types their username and password and is in immediately.
- **Family executor with no admin password (from `household-handover.md`):** taps **Forgot password**, enters the admin's username and the 16 words from the sealed **Recovery phrase** envelope, chooses a new password, and is in immediately.

### Screen 6 — Copying your photos and files

Inside the app, a calm top banner stays visible until the copy finishes (and can be tapped for full progress on the Jobs tab):

> **Copying your photos and files from Backup A — 42%**
> Leave Backup A plugged in until this finishes. You can browse or close this page; it will keep running.

When the job finishes:

> **Your Quark is restored.**
> All 14,820 files from the November 8 backup are back on this Quark.
>
> **[ Keep using Backup A for backups ]**   **[ Eject Backup A safely ]**

- Tapping **Eject Backup A safely** unmounts the drive without ever writing a byte to it.
- Tapping **Keep using Backup A for backups** remounts Backup A read-write, adds this replacement Quark's new unattended key slot using the restored Backup Key, and re-enables its backup schedule.

### Updating the printable household sheet (once Backup Keys ship)

When Ticket 4 ships, `lib/utils/household_sheet_document.dart` (#5224) adds:

- One fill-in line under **Where things are**: `Where the sealed Backup Key is kept` (still never a field for the words themselves).
- One plain step 7 under **What to do**: *"If the Quark itself is broken, lost, or replaced, plug the newest backup drive into a new Quark, open Quark on the home Wi-Fi, and follow the steps on screen using the sealed Backup Key."*
- One line in the boxed warning: *"Never write passwords, your recovery phrase, or your Backup Key on this sheet. Keep each sealed envelope apart from this sheet."*

## 6. Failure cases and recovery

| Failure case | How Quark detects it | What happens to the drive & new Quark | Plain message and recovery on screen |
| --- | --- | --- | --- |
| **Wrong Backup Key or typo** | Client flags words outside the 256-word list inline; server runs `restic snapshots --no-lock` behind rate limiting and gets wrong-password exit. | Drive untouched (read-only); new Quark stays uninitialized (0 accounts). | *"Those words did not open this backup drive. Check each word carefully, and make sure you are using the **Backup Key** envelope rather than a password or account recovery phrase."* |
| **Drive unplugged mid-backup on the old Quark** | Restic snapshots are atomic — an unfinished backup writes no snapshot. | Older complete snapshots remain intact and readable. | Offers the newest *complete* backup automatically. If zero complete snapshots exist: *"This drive was set up as a backup drive, but no backup finished on it. Try another backup drive."* |
| **Corrupted database dump or bad MAC** | `restic restore --no-lock` fails on `postgres_backup.dump`, or self-MAC check fails in staging. | Refused **before** DB commit; temp files deleted; new Quark stays uninitialized. | *"The backup from November 8 could not be read cleanly. Choose an earlier backup from this drive, or try your other backup drive."* (Shows the earlier-backup menu right there if the drive holds older snapshots.) |
| **Some files unreadable mid-copy (failing USB drive)** | One or more restic pack reads fail during `RestoreFiles` after DB commit. | Every readable file is still copied; unreadable paths are logged to `Restore summary.txt` (matching camera import's `Import summary.txt` in JN-SD-021). | *"Almost everything came back. 3 files could not be read from Backup A. Open **Restore summary.txt** to see which ones, or restore those missing files from your second backup drive."* |
| **Partial drive set / replacement storage too small** | Pre-commit check compares snapshot drive sizes against attached drives and built-in free space (`statfs`). | Refused or paused **before** DB commit until the person chooses a target that fits. | *"This backup holds 1.8 TB from your old **Photos** drive, and this new Quark has 900 GB free. Plug in an extra USB drive of at least 2 TB, or restore your accounts and built-in files first and copy **Photos** later."* |
| **Backup drive from a newer version of Quark** | `backups/quark-backup.json` (`minSchemaVersion`) and verified `MAX(version)` in staged `quark_migrations` are greater than this build's `latestVersion`. | Refused **before** DB commit; nothing written to database or drive. | *"This backup was made by a newer version of Quark (version X.Y.Z). Update this new Quark first, then try restoring again. Your backup drive has not been changed."* Offers **[ Update this Quark now ]** (wired to the signed OTA updater, Ticket 7) so a freshly unboxed box can update itself without creating a throwaway account first. |
| **Backup drive from an older version of Quark** | Staged `MAX(version)` in `quark_migrations <= latestVersion`. | Restored normally; `migratePostgres` migrates the schema forward inside the restore flow, exactly as `db.ImportDatabase` does (`internal/db/bundle.go:154`). | Works transparently with no warning. |
| **Backup drive made before Backup Keys shipped** | `backups/restic/config` exists, `hasBackupKey: false` (or `restic/keys/` has only 1 key slot). | Drive mounted read-only; no guess loop wasted. | *"This backup drive was made before Backup Keys were set up, so its key lived only on the old Quark. It cannot be opened on a new Quark without the old Quark's `restic.key` file."* |
| **Pre-#4686 legacy folder backup** | `backup_manifest.json` present, no `backups/restic/config`. | Drive mounted read-only; untouched. | *"This drive holds an older backup format that cannot restore a whole Quark automatically. Your files are still on the drive and can be copied with a computer."* |
| **Power cut or bumped USB cable mid-restore** | Before DB commit: Quark boots with 0 accounts. After DB commit: durable `snapshot-restore` job persists in PostgreSQL `jobs`. | Before commit: clean retry from Screen 1. After commit: job resumes automatically when drive is reconnected, skipping already-copied files (`IfNoneMatch: "*"`). | After reboot (post-commit): *"Backup A was unplugged while copying your files. Plug it back in to finish copying the rest."* |
| **Two backup drives plugged in at once** | Detector finds multiple mounted partitions with `backups/restic/config`. | Both mounted read-only; Quark never guesses silently. | Lists each detected backup drive with its size and last-backup date (when available) so the person picks the newest one. |
| **Drive plugged into an already-set-up Quark** | `users` has `>= 1` row. | Pre-setup restore routes return `409 Conflict`. Foreign repo guard refuses to `init`/`backup`/`prune` over the drive. | Treated as a read-only external drive; Settings > Storage notes *"This drive holds backups from another Quark. Nothing on it was changed."* |

### Handling missing USB data drives without breaking albums and favorites

When the old Quark had a separate USB data drive (say `Photos (USB 90C82C65)`) that was lost alongside the old Quark, the person on Screen 3 can choose either:

- **Put those files on built-in storage** (under a folder `Photos/`, if free space allows), or
- **Put those files onto a new USB drive** plugged into the replacement Quark (serial `USB NEW98765`).

Inside the restore transaction, Quark records the drive-serial mapping (`"90C82C65" -> ""` with path prefix `"Photos/"`, or `"90C82C65" -> "NEW98765"`) and rewrites `device_serial` (and `rel_path` when prefixed) across the tables that reference drive paths (`photo_album_items`, `photo_favorites`, `photo_visibility`, `photo_tags`, `photo_captions`, `photo_key_frames`, `photo_edits`, `photo_rotations`, `photo_imports`, `book_library`, `music_tracks`). If the person instead chooses to leave that missing drive for later, its rows keep their original `device_serial` and light up automatically once that drive is plugged in or restored later (matching JN-SD-020).

## 7. What to say until this ships

Answering question 4 of `#5226`: before Backup Keys and replacement restore ship, Quark should stop implying that a backup drive survives losing the Quark itself.

1. **Settings > Storage — "Why two backup drives?" sheet (`packages/quark_widgets/lib/src/system/data_protection_explainer_sheet.dart`):**
   - Replace the current Three copies outcome (*"A fire or theft at home leaves the drive you keep somewhere else. A failed drive leaves the other two."*) with honest interim wording:
     > *"A failed data drive leaves the copies on your backup drives. Today, backups can only be opened by this Quark — opening a backup drive on a replacement Quark is coming soon."*
2. **Settings > Storage — Backup drive role subtitle (`lib/widgets/storage_devices/role_dialog.dart`):**
   - Add one short sentence to the USB **Backup drive** subtitle:
     > *"Your other drives are copied onto it when you back up. Today, this Quark is needed to open the backup."*
3. **Printable household sheet (`lib/utils/household_sheet_document.dart`):**
   - Keep it honest: it already does not promise that a backup drive can replace a dead Quark. Add one quiet note beneath the backup-drives fill-in line (or leave it as-is if Ticket 1 and Ticket 4 ship close together): *"Backup drives currently open only on this Quark."*

Ticket 1 ships these copy updates immediately, and Ticket 4 restores the full fire/theft promise once Backup Keys and replacement restore are live.

## 8. Relationship to off-site backups (#4448) and account keys (#2633)

- **Off-site backups (`#4448`):** [`docs/design/offsite-backup.md`](offsite-backup.md) (#5371) converges on the same two-slot `restic` model — Slot 1 `<DataDir>/restic.key` for unattended backups and Slot 2 a dedicated 16-word Household Backup Key kept separate from personal account recovery phrases and off the household sheet:
  - **Phase 1 (rotated away USB drive):** An away USB drive is literally a restic backup drive carrying the same Backup Key slot and opens on a replacement Quark through this exact flow with zero changes.
  - **Phases 2 and 3 (BYO S3/B2 or friend's Quark):** Online targets reuse the same 16-word Backup Key, `--no-lock` inspection, self-consistent dump MAC verification, database sanitization, and durable file restore, differing only in transport.
  - **One shared open choice to align:** `offsite-backup.md` recommends **not** saving the 16-word Backup Key on the live Quark's disk (asking the admin to enter it once when adding another target, or rotating to a new 16-word phrase if the paper is lost), whereas Section 2 here recommends storing the 16-byte seed in `<DataDir>/backup-recovery.key` (`0600`, beside `restic.key`) so new backup drives enroll automatically and a lost paper copy can be re-viewed while the Quark still works without stranding an away drive. Open Question 2 below (mirroring Open Question 3 in `offsite-backup.md`) asks Brandon and James to pick one answer for both docs.
- **Account key hierarchy (`#2633`):** This design respects the clean separation between **storage/appliance keys** and **personal account keys**. `restic.key` and `backup-recovery.key` protect household storage at rest on removable drives; they never touch or weaken any account's `vaultKey`, `boxSeed`, `signSeed`, or `kemSeed`, which remain end-to-end encrypted inside `postgres_backup.dump` under each account's own password and personal recovery phrase.

## 9. Follow-up build tickets

Each ticket is scoped to one reviewable pull request in landing order under `#517`. Sizes follow `S` (1–2 days), `M` (3–5 days), `L` (1–2 weeks).

### Ticket 1 — Honest interim copy on the Storage page and household sheet

- **Size:** `S`
- **Difficulty:** `mechanical` (well-specified copy update with no design judgment).
- **Touches encryption:** No.
- **Depends on:** None (can ship immediately while the rest is in progress).
- **Key files:** `packages/quark_widgets/lib/src/system/data_protection_explainer_sheet.dart`, `lib/widgets/storage_devices/role_dialog.dart`, `lib/utils/household_sheet_document.dart`, plus their widget/unit tests.
- **Done when:** Neither the Storage page nor the household sheet implies that a backup drive can be opened on a replacement Quark yet; updated unit/widget tests pass.

### Ticket 2 — Read-only mount for foreign backup drives and foreign-repository guard

- **Size:** `M`
- **Difficulty:** `standard` (well-scoped Linux/udisks2 mount option and backup-package guard).
- **Touches encryption:** No.
- **Depends on:** None.
- **Key files:** `pkg/util/storageutil/udisks2.go`, `pkg/util/storageutil/partition.go`, `pkg/util/storageutil/auto_mount.go`, `internal/server/server.go`, `pkg/util/deviceutil/set_role.go`, `pkg/backup/restic.go`.
- **Done when:**
  - `udisksClient` supports `MountReadOnly` (`options: "ro"`).
  - On an uninitialized Quark (0 users), `watchUsbDevices` mounts newly connected USB drives read-only and skips `InitializeDeviceDataDir`.
  - A detector helper identifies restic backup drives (`backups/restic/config`), legacy folder backup drives (`backup_manifest.json`), and non-backup drives without writing to them.
  - On a live Quark, `SetRole(snapshot-backup)`, `ExecResticRunner.Init`, `SnapshotBackup`, and `ForgetExpired` refuse to modify any existing `backups/restic/config` that does not belong to this Quark.

### Ticket 3 — Household Backup Key (`restic key add`) and non-secret `backups/quark-backup.json` descriptor

- **Size:** `M`
- **Difficulty:** `hard` (touches restic key management, file permissions, key-slot tracking, and rotation invariants).
- **Touches encryption:** Yes (manages a second restic key slot; no custom crypto primitives — uses `authutil.wordlist` + restic's native `scrypt` key slots).
- **Depends on:** Ticket 2.
- **Key files:** `pkg/backup/restic.go`, `pkg/backup/restic_fake.go`, `pkg/backup/snapshot.go`, `pkg/backup/backup_key.go` (new), `internal/storage/handlers_backups.go`, `internal/storage/routes.go`.
- **Done when:**
  - `<DataDir>/backup-recovery.key` (`0600`, 16 random bytes mapped 1-to-1 to `authutil.wordlist`, never archived in snapshots or DB dumps) is generated on first backup-drive setup or on demand.
  - `ExecResticRunner.Init` and backup-drive enrollment add the normalized 16-word Backup Key as a second restic key slot (`restic key add`) and write/update the non-secret `backups/quark-backup.json` sibling file (including `quarkId`, `minSchemaVersion`, `quarkVersion`, `lastBackupAt`, `hasBackupKey`, `backupKeySlotId`).
  - `snapshotMeta` (`meta:` tag) also records `quarkVersion` and `schemaVersion` inside the authenticated snapshot.
  - Admin-only, password-re-confirmed routes (`GET /api/v1/storage/backup-key`, `POST /api/v1/storage/backup-key/rotate`, `POST /api/v1/storage/backup-key/acknowledge`) return/rotate the 16 words and track per-drive slot status so unplugged drives needing enrollment or rotation are surfaced in protection/device status.
  - Integration test verifies standard `restic` opens a Quark backup drive using **only** the 16 words with `<DataDir>/restic.key` deleted.

### Ticket 4 — Settings > Storage Backup Key UI and updated household sheet

- **Size:** `M`
- **Difficulty:** `standard` (well-scoped Flutter settings flow and PDF sheet update).
- **Touches encryption:** No (reads/displays words over authenticated admin routes; never caches them).
- **Depends on:** Ticket 3.
- **Key files:** `lib/widgets/system/storage_tab.dart`, `lib/pages/settings_page.dart`, `lib/utils/household_sheet_document.dart`, `packages/quark_widgets/lib/src/system/data_protection_explainer_sheet.dart`, `docs/user-journeys/storage-devices.md`.
- **Done when:**
  - Setting up a first backup drive guides the admin to write down the 16-word Backup Key in a sealed envelope (same calm pattern as `RecoveryPhraseStep`), and Settings > Storage lets an admin re-view or rotate it behind password re-entry.
  - Existing backup drives missing a Backup Key slot (or on an old rotated slot) show a plain prompt on their card and enroll automatically once plugged in.
  - The printable household sheet adds the fill-in line for where the sealed Backup Key is kept, adds plain step 7 for replacing a broken Quark, and preserves every secret-exclusion test.
  - `DataProtectionExplainerSheet` is updated once Ticket 6 lands (or gated behind this rollout).

### Ticket 5 — Pre-setup backup inspection and full replacement restore backend

- **Size:** `L`
- **Difficulty:** `hard` (cross-package database import, self-MAC validation, schema version gate, table sanitization, drive-serial remapping, and atomic uninitialized-only transition).
- **Touches encryption:** Yes (passes user-supplied Backup Key to ephemeral `0600` file for `--no-lock` restic unlock, verifies self-consistent dump MAC, installs fresh `restic.key` + restored `backup-recovery.key`).
- **Depends on:** Ticket 2, Ticket 3.
- **Key files:** `pkg/backup/replace_restore.go` (new), `pkg/backup/restic.go`, `pkg/backup/restore_files.go`, `pkg/backup/schedule.go`, `internal/db/bundle.go`, `internal/storage/handlers_replace_restore.go` (new), `internal/server/routes.go`.
- **Done when:**
  - Uninitialized-only routes (`GET /api/v1/setup/backup-drives`, `POST /api/v1/setup/backup-drives/inspect`, `POST /api/v1/setup/backup-drives/restore`) are rate-limited and return `409 Conflict` as soon as `users` has any row.
  - Inspection uses strictly `--no-lock`, verifies self-consistent `postgres_backup.dump.mac` in an ephemeral staging schema, refuses `dump.schemaVersion > latestVersion` with a structured `backup_from_newer_version` error carrying `requiredQuarkVersion`, checks free disk space, and returns Quark name, backup date, available runs, drives/sizes, and admin usernames.
  - Commit runs `LOCK TABLE users IN EXCLUSIVE MODE` + `RequireUninitialized`, restores the full dump, migrates older dumps forward, truncates ephemeral tables (`sessions`, `jobs`, `login_guard_*`, `upload_sessions`, `connected_devices`, `file_index`, `file_content`), pauses `backupSchedule:*`, applies any chosen missing-drive `device_serial`/`rel_path` remapping, writes fresh `restic.key` + restored `backup-recovery.key`, and enqueues the durable `--no-lock` file-restore job (which records any unreadable files to `Restore summary.txt`).
  - Post-restore route `POST /api/v1/storage/devices/snapshot-backup/adopt` (admin-only) remounts the restore drive read-write, adds the new `restic.key` slot using `backup-recovery.key`, and unpauses its schedule (and handles adopting a second/off-site backup drive plugged in later).
  - Full integration tests cover: fresh-hardware restore end to end (files, accounts, vault unlock with old password, E2EE chat unlock, albums), wrong key, newer-version refusal, older-version forward migration, partial/unreadable pack summary, missing-drive remapping, power-cut/resume idempotency, and zero bytes written to the restore drive.

### Ticket 6 — First-boot replacement restore wizard and post-restore progress UI

- **Size:** `M`
- **Difficulty:** `standard` (well-scoped Flutter onboarding wizard, live word-list validation, and progress banner).
- **Touches encryption:** No.
- **Depends on:** Ticket 5.
- **Key files:** `lib/pages/setup_page.dart`, `lib/pages/replace_restore_page.dart` (new), `lib/widgets/setup/` (new restore widgets), `lib/pages/login_page.dart`, `lib/widgets/system/storage_tab.dart`, `docs/user-journeys/storage-devices.md`.
- **Done when:**
  - All six screens from Section 5 work on mobile, desktop, and web, including live USB hotplug detection on the welcome screen and inline 256-word typo hints.
  - All failure cases in Section 6 show plain-language guidance with zero technical jargon.
  - After DB commit, the user lands on Sign-in with the warm banner, sees the live background copy banner after signing in, and gets **Keep using \<drive\> for backups** and **Eject \<drive\> safely** once copying completes.
  - Once shipped, re-enable the full fire/theft statement on `DataProtectionExplainerSheet`.

### Ticket 7 — Pre-setup OTA update when a backup drive is from a newer Quark version

- **Size:** `S`
- **Difficulty:** `standard` (well-scoped pre-setup bridge to the existing signed NixOS/OTA updater).
- **Touches encryption:** No (relies on existing signed update verification).
- **Depends on:** Ticket 5, Ticket 6.
- **Key files:** `internal/system/` (OTA updater routes), `internal/server/routes.go`, `lib/pages/replace_restore_page.dart`.
- **Done when:** When pre-setup inspection returns `backup_from_newer_version`, the uninitialized Quark offers **[ Update this Quark now ]**, triggers only the official signed update channel (refused once any user exists), restarts onto the newer build, and returns to Screen 1 with the backup drive still mounted read-only.

### Ticket 8 — Include `chat-attachments/` in snapshot backups and replacement restores

**Built in #5444.**

- **Size:** `M`
- **Difficulty:** `standard` (adds an already-encrypted directory to `SnapshotBackup` and `RestoreFiles`).
- **Touches encryption:** No (chat attachments are already client-side encrypted ciphertext).
- **Depends on:** Ticket 5 (can land independently afterwards).
- **Key files:** `pkg/backup/restic.go`, `pkg/backup/snapshot.go`, `pkg/backup/replace_restore.go`, `internal/chat/attachments.go`, `docs/architecture/backup.md`.
- **Done when:** `SnapshotBackup` archives `<DataDir>/chat-attachments/` (when present) inside the same restic snapshot and records its host path in `meta:`, and replacement restore restores those ciphertext files so chat images and file attachments open alongside restored chat messages.

## 10. Open questions for Brandon and James

1. **Dedicated 16-word Household Backup Key vs. each admin's existing 16-word personal recovery phrase (Section 2):** Do we want a dedicated 16-word **Backup Key** per Quark (recommended: keeps personal vaults/chats isolated from hardware restore, never breaks off-site drives when someone rotates their personal recovery phrase, works with vanilla `restic`, and can be re-viewed in Settings > Storage while the Quark is alive) — or do we prefer reusing each admin's existing personal recovery phrase via a domain-separated KDF slot so families have one fewer envelope?
2. **Keeping `<DataDir>/backup-recovery.key` on the live Quark vs. never saving the 16 words on disk (Section 2, shared with `offsite-backup.md` Open Question 3):** Is storing the 16-byte Backup Key seed beside `restic.key` (`0600`, never in any snapshot or database dump) acceptable so Backup Drives 2 and 3 enroll automatically and an admin can re-view a lost paper copy while the Quark still works — or should the Quark never store the 16-word key on disk (requiring re-entry when adding another drive and key rotation if the paper is lost)?
3. **Sign-in right after the 5-second DB commit vs. checking an admin credential before commit (Section 2):** Confirm committing the database right after the Backup Key unlocks and the user confirms (then landing on the normal Sign-in / Forgot password screen while files copy in the background), rather than asking for an admin password or personal recovery phrase before the database commit.
4. **Pre-setup signed OTA update (Ticket 7):** Confirm exposing a signed-only **Update this Quark now** action on the pre-setup "newer backup version" screen so a non-technical person unboxing a spare Quark does not have to create a throwaway account just to update it before restoring.
5. **Chat attachments in snapshots (Ticket 8):** Confirm adding `<DataDir>/chat-attachments/` to snapshot backups as a follow-up ticket so restored chats keep their photos and files, or keep chat attachments out of scope for v1.

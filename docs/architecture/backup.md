# Backup

`pkg/backup` copies a Quark onto a managed device that holds the `snapshot-backup` role. This page covers what a
snapshot holds, how its runs are listed and deleted, how a backup drive is backed up onto on a schedule, how a restore
or verify picks one, how the chat, vault and library tables get into it and back out, how an admin is reminded to
take one, and how protected the files are.

## What a snapshot holds

Each backup drive holds one encrypted [restic](https://restic.net) repository, `backups/restic` at the root of the
drive's files directory (`ResticRepoDir`), and each snapshot is a **run**: one restic snapshot in that repository
(#4686). `SnapshotBackup` creates the repository on the first run (`restic init`) and then runs one `restic backup`
over every source drive and the database dump.

```text
backups/
  restic/
    config
    data/
    index/
    keys/
    snapshots/
    ...
```

| What a run holds                     | What it is                                                                         | Written by           |
| ------------------------------------ | ---------------------------------------------------------------------------------- | -------------------- |
| each source drive's files directory  | the drive's files, archived from its host path                                     | `SnapshotBackup`     |
| `postgres_backup.dump`               | a custom-format `pg_dump` of the whole database, every table                       | `ExportDatabaseDump` |
| `postgres_backup.dump.mac`           | the MAC that binds the dump to this Quark ([Binding](#binding-a-backup-to-this-quark)) | `SnapshotBackup`     |
| the `meta:` tag                      | the run's name, when it completed, which drive each archived path is, and where the dump sits | `SnapshotBackup`     |

- **The repository key.** restic encrypts the repository under the password in `restic.key` in the data directory,
  32 random bytes written the first time a backup runs (`EnsurePasswordFile`), or the file
  `QUARK_RESTIC_PASSWORD_FILE` names. The key is not in any snapshot, so the drive alone opens nothing. A Quark
  rebuilt without that file opens its old backup drives with the Backup Key instead
  ([Restoring onto a replacement Quark](#restoring-onto-a-replacement-quark)).
- **Run name.** `YYYY-MM-DD HH.MM` (`runFolderLayout`), the minute the run started in the Quark's local time (#4032).
  It is a name, not a folder: it lives in the snapshot's `run:` and `meta:` tags. A second run started in the same
  minute is `<minute> (2)`, then `(3)`, and so on (`newRunFolder`). Delete takes that name; restore and verify also take
  the restic snapshot id.
- **Drive names.** Built-in storage is `Built-in storage`. Any other drive is its name and the first 8 characters of
  its serial, as `Photos (USB 90C82C65)` (`driveDirName`). The `meta:` tag records, for each one, the drive's serial,
  its name when the run was taken, and the host path restic archived, and restore finds a drive there, never by
  parsing the name.
- **The database dump.** `stageDatabaseDump` runs `pg_dump --format=custom` into a fixed folder in the Quark's data
  directory, `<data dir>/quark-db-dump-<target serial>` (`quark-db-dump` for built-in storage, `dbDumpStagingDir`),
  writes its MAC beside it, and hands the folder to the same `restic backup`, so the dump and the files are one
  snapshot. The folder is the same for every backup onto a drive, so restic sees the same paths each time and finds
  the previous snapshot to compare files against. It is in the data directory, not the shared temp directory, so
  another user on the host cannot create it first and two Quarks with data directories of their own never share it.
  The multi-instance harness gives most instances a `HOME`, so a data directory, of their own; instances that share
  one (`addWithHome`) share the folder, but only one backup per target drive runs at a time across instances (the
  jobs table, `BackupInProgressError`), so they never use it at once. Within a process the drive's lock keeps it to
  one backup at a time; it is created `0700`, a folder a crashed run left is emptied first, and the folder is deleted
  when the run ends. The snapshot keeps its path in the `meta:` tag (`dbHostDir`, `dbFile`), which is how a restore
  finds it again, so snapshots staged in a random `quark-db-dump-*` folder in the temp directory before #5152, or in
  the temp directory's fixed folder, restore the same way. The first backup onto a drive after the folder moved has a
  new set of paths, so restic finds no parent snapshot and reads every file once; the stored data still
  deduplicates. `pg_dump`, `pg_restore` and `psql` come from the PostgreSQL client tools (`ErrPostgresToolsNotFound`
  when they are missing).
- **Unchanged files.** restic stores data deduplicated, so a file unchanged since an earlier run costs no new space,
  on any file system. Each run is still complete on its own, so deleting any run never breaks another.
- **Kept originals are copied.** restic archives each drive's files directory whole, hidden folders included, so
  `.quark-originals`, where an edited photo keeps the file it held before ([Photo edits](photo-edits.md)), is in
  every run and a restored photo can still be reverted.
- **What is left out.** For each source drive the backup passes `--exclude=<host path>/backups`, the drive's own
  top-level `backups` folder named by its absolute path with glob characters escaped, so a user folder called
  `backups` deeper down is still copied (#5156). That keeps a drive's own repository out when built-in storage is a
  backup drive and is later copied onto a USB backup drive. It also passes `--exclude=.quark-versions` and
  `--exclude=.quark-gdrive-checkpoint.jsonl`, which have no `/` and so match that name at any depth.

The sources are the data drives: every managed device but the target and the other `snapshot-backup` drives
(`gatherSourceDevices`), so one backup drive never holds a copy of another (#4037). A backup can be given
`sourceSerials`, the data drives to copy, and then copies only those and is named after them (#3984). Built-in
storage is the serial `""`, as it is for a target. A named serial that is the target, another backup drive, or not
attached is refused before the job is queued (`ErrSourceNotDataDrive`, a 400). Empty or absent is every data drive.
A drive named but unplugged between the start and the run is skipped, as any source is.

The dump holds every table, accounts, sessions, groups and access grants included. The rows of the two search
indexes, `file_content` and `file_index`, are left out (`--exclude-table-data`, #5444): no restore reads them and the
server fills them again from the files, so they would only make each copy bigger. Only the chat, vault and library
restores read it back, each its own tables ([Restoring and verifying a run](#restoring-and-verifying-a-run));
nothing restores the whole dump. To move a whole Quark, use `quark bundle export`
([Moving a whole Quark to a new install](bundle.md)).

### Older snapshots

Two layouts came before the restic repository, and **neither is read.** Before #4032 a snapshot wrote straight into
the root of the backup drive's files directory (an `internal/` folder and one `<name>_<serial8>/` folder per drive,
beside `backup_manifest.json`). From #4032 to #4686 each run was a folder, `backups/<run>/`, holding one folder per
drive, `backup_manifest.json`, and the SQLite exports `chat_backup.db`, `vault_items_backup.db` and
`library_backup.db` with their `.mac` files. Restore, verify, the run list and protection status read the restic
repository only (`ListRuns`), and nothing deletes the old folders. Take a new backup after upgrading; the old folders
can then be deleted by hand.

## The run lifecycle

The restic repository is the only record of which backups exist and what each holds (#4044). Deleting a run is
forgetting its snapshot; no table has to follow. Both routes are admin-only.

```mermaid
stateDiagram-v2
  [*] --> Running : a backup starts restic backup
  Running --> Complete : restic writes the snapshot
  Running --> [*] : the backup fails or is canceled; no snapshot is written
  Complete --> [*] : deleted by an admin (restic forget --prune)
  Complete --> [*] : expired by the retention policy after a later backup
```

- **Listing.** `GET /api/v1/storage/devices/snapshot-backup/runs?deviceSerial=` (`backup.ListDriveRuns`) lists a
  backup drive's runs, newest first, from `restic snapshots --tag quark-backup`: each run's `folder` (its name),
  `completedAt`, `drives`, and `sizeBytes`, restic's `total_bytes_processed` for the snapshot. A file shared between
  runs counts in each, so deleting a run can free less than its size. `futureDated` marks a run stamped more than
  `clockTolerance` after now, which stops [retention](#retention). A drive with no repository yet has no runs. A
  drive without the `snapshot-backup` role is a 400, and one that is not attached is a 404.
- **Deleting.** `DELETE /api/v1/storage/devices/snapshot-backup/runs`, body `{"deviceSerial": ..., "run": ...}`
  (`backup.DeleteRun`), runs `restic forget <id> --prune` on one listed run, for good; it does not go to the trash.
  Every run is complete on its own, so no other run loses a file. Any other name is a 404. It is a 409
  (`ErrDriveBusy`) while a backup onto the drive is pending or running, while a restore job for that run is pending or
  running (`GetActiveRestoreJob`; the job's params name its run), and while anything else holds the
  [drive's lock](#the-drives-lock), which the delete holds until its prune ends. Afterwards the drive's
  `backupRuns:<serial>` row is rewritten, so the protection status reads without the run, and `backup_deleted`
  is published with the drive's serial and the run. Like the other backup events it reaches admins only.
- **Retention.** See [Retention](#retention): each successful backup expires old runs on its own.

## Retention

After each successful backup, still inside the backup job and under the drive's lock, `expireOldRuns` removes the
runs the fixed policy no longer keeps (#5152). There is no setting for it.

- **Policy.** `expiredRuns`, a pure function, decides; restic only removes what it returns. Runs are grouped by the
  serials of the drives they copied (`driveSetKey`), not by host name or paths, so a renamed host, a drive mounted
  somewhere else, or a snapshot staged in an old random dump folder stays in its group. Within a group, newest first,
  it keeps the newest run of each of the 7 most recent days, 4 most recent ISO weeks and 6 most recent months that
  have runs (`keepDaily`, `keepWeekly`, `keepMonthly`). Periods are counted over the runs, not back from now, so a
  group backed up monthly keeps 6 months. Days, weeks and months are UTC: the buckets do not move when the device's
  time zone is changed, and the result is the same on any machine. Unlike restic's `--keep-*`, a group with fewer
  periods than asked for does not also keep its oldest run. The newest run of each group and the run the backup just
  made are never removed.
- **Clock guard.** A board with no hardware clock can boot with the wrong time, and a clock can be set back. When the
  run just made is stamped earlier than any run already on the drive, or any run is stamped more than 5 minutes
  (`clockTolerance`) after now, or the run just made is not listed, nothing is removed and the reason is logged
  (`errRetentionSkipped`). A run stamped in the future blocks every prune until its date passes, so the list route
  marks it (`futureDated`, `stampedAhead`) and the drive's card names it and says to check the clock, then delete it
  (#5183).
- **How.** `ExecResticRunner.ForgetExpired` lists the `quark-backup` snapshots, calls `expiredRuns`, and, when it
  returns any, removes them in one `restic forget <ids> --prune --max-unused 10%`. A pack nothing uses any more is
  deleted whatever the limit; `--max-unused 10%` (`resticMaxUnused`), twice restic's default, leaves more partly used
  packs alone rather than reading and rewriting their live data over USB, which also needs free space a nearly full
  drive lacks. Prune's memory and time on the ARM device have not been measured. `FakeResticRunner` removes nothing.
- **Progress.** The job reads `PRUNING` from the end of the copy until the old runs are gone, and the card "Removing
  old backups from Backup A".
- **When it does not run.** Not after a failed or canceled backup, and not while a restore of that drive is pending
  or running (`GetActiveRestoreJob`): it is waiting for the drive's lock, and the run it wants must still be
  there. Those runs go after the next backup. A failed prune is logged and the backup still succeeds; runs a failed `forget --prune`
  removed before its prune failed are found by listing the snapshots again.
- **Events.** Each removed run publishes `backup_deleted`, as a delete does, and the drive's `backupRuns:<serial>` row
  is rewritten with the run list once the backup completes.
- **Stale locks.** restic refuses an exclusive lock while any other exists, stale or not, so a prune or backup killed
  mid-run (a power cut, a canceled job) would make every later backup fail with "repository is already locked". Each
  backup first runs `restic unlock`, which removes the locks restic calls stale: from a process on this host name that
  is gone, or not refreshed for 30 minutes, which after a large clock jump can be a live one. It runs under the
  [drive's lock](#the-drives-lock), so no lock of this process can be live. A second Quark on another data directory
  backing up onto the same repository, or two instances sharing one host name, can still have a live lock removed.
- **Out of space.** restic 0.20.0 writing to a full volume exits 1 with `no space left on device` and the path of the
  pack it was writing. A backup whose output carries both that text and the repository's path fails with "not enough
  space on <drive> for this backup: delete old backups or use a bigger drive" (`ErrNotEnoughSpace`), which the app
  shows as it is. A full disk elsewhere, such as restic's cache, keeps restic's own error. A failed backup expires
  nothing, so an admin deletes old runs by hand or gives the drive more room.

## Scheduled backups

Each backup drive can carry a schedule (#3984), kept in one settings row, `backupSchedule:<serial>`, as JSON:
`{"cadence": "off|daily|weekly|monthly", "sourceSerials": [...]}`. No row, a row that does not parse, or an unknown
cadence is `off`. Empty `sourceSerials` is every data drive. A schedule is the drive's own, so it outlives the drive
being unplugged; one left on a drive that loses the role does nothing until the role comes back.

- **Due.** A schedule is due when its cadence is not `off` and the newest run on the drive holding any of its sources
  (any run, when every data drive is scheduled) completed longer ago than the cadence, 24 hours, 7 days or 30 days, or
  there is no such run. The runs are read as protection status reads them (`DriveCopies`): from the repository when the
  drive is attached, from its `backupRuns:<serial>` row when it is away. "Any" rather than "all" of the sources keeps a
  source that is gone for good from making the drive due again after every run.
- **Trigger.** `backup.StartDueBackups` runs every 15 minutes, once across instances (`workerutil.RunPeriodically`,
  `backup-schedule`), and on every device change (`OnDevicesChanged`, registered after the VFS namespace sync), so an
  overdue drive starts within one USB poll of being plugged in. For each `snapshot-backup` drive whose schedule is on,
  it skips a drive that is not attached or not due, and starts `StartSnapshotBackup` as the system (user 0) with the
  schedule's sources. A source that is no longer an attached data drive is left out of that run, and when none is
  left nothing starts. A backup already pending or running is skipped silently: two triggers at once, on one instance
  or two, queue one backup, because the jobs table allows one per target. A Replace soon drive is skipped and
  logged: a schedule never stands in for the health acknowledgment. Any other failure is logged and the next drive is
  tried.
- **Backoff.** A backup that fails leaves no run, so its drive stays due. The row records `lastStartedAt` each time
  the schedule queues a backup, and no other starts until 6 hours have passed (`scheduleRetryAfter`), or the cadence
  if that is shorter. Retry in Jobs still starts one at once, and saving the schedule clears `lastStartedAt`.
- **API.** Both routes are admin-only. `GET /api/v1/storage/devices/snapshot-backup/schedule?deviceSerial=` answers
  `{deviceSerial, cadence, sourceSerials, due, waitingForDrive}`; `waitingForDrive` is `due` on a drive that is not
  attached, which the app shows as due and starting once the drive is plugged in.
  `PUT /api/v1/storage/devices/snapshot-backup/schedule`, body `{deviceSerial, cadence, sourceSerials}`, saves it for
  a drive that may be away. An unknown cadence, a drive without the role, or a source that is the drive or another
  backup drive is a 400; a source that is not attached is kept. When the new schedule is due and the drive is
  attached, the backup starts at once and the response carries its `jobId`. It publishes `backup_schedule_changed`
  with the drive's serial, which reaches admins only, like the other backup events.

## Scheduled checks

The Quark checks its own backups (#4447) with the same check **Verify** runs: `restic check` on the drive's
repository, without reading every file's data (no `full`). It never reads a backed-up file whole; restic streams
the repository's metadata from the drive.

- **When.** `backup.CheckDueBackups` runs every 15 minutes, once across instances (`workerutil.RunPeriodically`,
  `backup-check`), in a loop of its own so a long check never holds up a scheduled backup's start. It checks each
  attached `snapshot-backup` drive that holds a run and is due: a run completed after its last check (so a scheduled
  backup, or one started by hand, is followed by a check within 15 minutes), or a last check 7 days old
  (`backup.CheckEvery`). A drive that is away, holds no run, or has a backup or restore pending or running is left
  for a later pass, and keeps its last result.
- **Record.** The result is one settings row per drive, `backupCheck:<serial>`, as JSON
  `{"checkedAt", "run", "passed"}`. `passed` is false when restic reports anything missing, damaged, or any error.
  No table and no migration. **Verify** from the drive's card still answers only its caller and records nothing.
- **Locking.** `restic check` takes the repository's exclusive lock, so a check and a backup of the same drive share
  the [drive's lock](#the-drives-lock): a backup that starts during a check waits for it, and a check skips a drive
  whose lock is held. The jobs table already keeps a check off a drive with a backup or restore pending or running on any
  instance.
- **Event.** Each check publishes `backup_checked` with `{deviceSerial, passed}`. Unlike the other backup events it
  reaches every account, since every account reads the line it changes.

A failed check drops the drive's copies made before it from the protection level, and raises `backup_check_failed`
for admins ([How protected the files are](#how-protected-the-files-are), [Backup reminders](#backup-reminders)). A
copy made after the failed check counts until its own check, which follows within 15 minutes.

## Restoring and verifying a run

Restore files (`POST /api/v1/storage/devices/snapshot-backup/restore-files`), restore vaults (`.../restore-vault`),
restore chat (`.../restore-chat`), restore albums and favorites (`.../restore-library`) and verify (`.../verify`) each
take an optional `run`, a run name as the run list gives it or a restic snapshot id. Empty or absent is the newest
run, and each answer's `run` names the one used. Only a listed run is read: an unknown name is a 404.

- **Restore files** (`backup.StartRestoreFiles`) maps each drive in the run to its drive through the `meta:` tag's
  drives, never through the drive's name. restic restores the drive's archived path into a temp directory, and each
  file is copied from there onto the drive. A drive that is attached gets its files back; a file already there is
  kept as it is. With `missingToBuiltIn`, a drive that is gone has its files put in a folder of the same name on
  built-in storage; without it, they stay in the backup and the answer names them. The job's params record the run,
  which is what holds a delete of that run off while the restore runs.
- **Restore vaults**, **restore chat** and **restore albums and favorites** each read the run's
  `postgres_backup.dump` ([Restoring from the database dump](#restoring-from-the-database-dump)).
- **Verify** (`backup.VerifyBackup`) runs `restic check` on the drive's repository, and with `full`,
  `restic check --read-data`, which reads every pack. A drive with no run is a 400 with `ErrNoManifest`, "nothing to
  verify yet: back up onto this drive first". Restore on such a drive is a 404 (`ErrNoSnapshot`), which the app shows
  as "There are no backups on this drive yet. Back up onto it first."

In the app, the restore dialogs name the run they read ("From the backup of Nov 2, 09.00.", the run name in the
Quark's local time) and offer a menu of the drive's runs when it holds more than one. Verify checks the newest run
and its snack bar names it ("Verified the backup of Nov 8, 07.10: 1204 files OK.").

## The database dump

Every snapshot carries one `postgres_backup.dump`: `pg_dump --format=custom --no-owner --no-acl` of the live
database, limited to Quark's schema when the connection names one (`pgDumpArgs`), and asks for no password. The
chat's message bodies, reactions and channel keys are encrypted on the client under keys the Quark never holds, and
each account's vault items under that account's vault key, which is stored only wrapped under the account's password
and, when the client had it, its recovery phrase. The dump is exactly as private as the database it came from, and
the restic repository encrypts it again under `restic.key`.

`pg_dump` writes to a temp name in the staging directory, the file is flushed, its MAC is written, and it is renamed
into place (`exportPostgresDump`), so a failed dump fails the run and leaves no half-written file in the snapshot.

The dump does not carry the files the database points at. `chat_attachments` names each attachment's ciphertext
file, which lives under `chat-attachments` in the data directory. A backup that takes the dump archives that
directory in the same snapshot and names its host path in the `meta:` tag (`chatHostDir`, #5444); a Quark nobody
has sent a file on has no such directory and archives none. The files are ciphertext made on the sender's device,
and nothing in the backup reads them. A restore onto a replacement Quark streams them back to
`<data dir>/chat-attachments/<channel id>/<id>`, mode 0600, never over a file that is already there
(`writeRestoredChatAttachment`). **Restore chat** on a living Quark restores rows only. Nothing else in the data
directory is copied. An
anonymous poll's answer carries a voter tag and no `user_id` (#3942); the key the tags are made with is
`secrets/chat-poll-voter.key` in the data directory, so the backup alone does not tie an anonymous answer to an
account. A restore onto the Quark that wrote it finds each account's own answer again; anywhere else the answers
count but belong to nobody. See [`docs/chat-security.md`](../chat-security.md#voter-tags). The hidden originals an
edit keeps for **Revert** are files, not rows, and come back with Restore files.

## The drive's lock

Every operation that runs a restic command taking a lock on a drive's repository first holds that drive's in-process
lock (`driveLock`, #5183), so two of them never meet in the repository and a restic lock a backup finds when it starts
was left by a dead process.

- **Jobs wait.** A backup with its prune (`SnapshotBackup`) and a file restore (`RestoreFiles`) wait for the lock,
  and stop waiting when the job is canceled.
- **Requests are refused.** A verify (`VerifyBackup`), a delete (`DeleteRun`), and a vault, chat or library restore
  answer 409 (`ErrDriveBusy`) when it is taken. A scheduled check skips the drive until its next pass.
- **Listing takes neither lock.** `restic snapshots` runs with `--no-lock`, so the run list and the protection status
  answer during a long backup or prune.

## Restoring from the database dump

Each restore checks the drive and the run the same way, in `extractBoundDBFromDrive`: the drive must have the
`snapshot-backup` role (`ErrChatRestoreRoleRequired`, `ErrVaultRestoreRoleRequired` or
`ErrLibraryRestoreRoleRequired`, a 400), the run is resolved as above, `restic restore --include <dbHostDir>` pulls
the dump and its MAC into a temp directory (`RestoreDB`), and the dump must carry this Quark's
[binding](#binding-a-backup-to-this-quark). `RestoreDB` runs under the [drive's lock](#the-drives-lock); when it is taken the restore is a 409 (`ErrDriveBusy`) rather than restic's own "repository is
already locked" or "no matching ID". A run with no dump is a 404, which names the file but not where the drive
is mounted. Each route takes `{"deviceSerial": ..., "password": ..., "run": ...}`, re-confirms the admin's auth key
the way `DELETE /vault` does (#3615), shares the sign-in rate limit, and writes every attempt past the password check
to the server log with the admin, the drive's serial and the run.

### Restoring chat

`ImportChat` restores the nineteen chat tables (`chatTables`: `chat_servers`, `chat_channel_areas`, `chat_channels`,
`chat_channel_members`, `chat_channel_pseudonyms`, `chat_channel_labels`, `chat_channel_joins`, `user_chat_keys`, `chat_channel_keys`,
`chat_key_grants`, `chat_channel_events`, `chat_messages`, `chat_pinned_messages`, `chat_channel_resources`, `chat_system_notices`, `chat_reactions`, `chat_polls`, `chat_poll_answers`,
`chat_attachments`) from the dump (`restorePostgresTables`).

- **It restores only into an empty chat.** A chat with any message, or any channel other than the `general` a new
  install starts with, is refused with `ErrChatNotEmpty`, a 409; there is no merge.
- The restore is staged as the vault restore is (#5150): the chat tables, `users` and `groups` are restored into a
  staging schema (`quark_restore_<random>`), checked and pruned there, and copied into the live tables in one
  transaction, with the foreign keys on. `pg_restore` runs without `--disable-triggers`, which needs a superuser, so
  the restore works for the appliance's role. In that transaction `DELETE FROM chat_servers` clears what an empty chat
  holds, a matched account's live `user_chat_keys` row gives way to the backup's, identity sequences are moved past
  the restored ids (`db.AdvancePostgresIdentities`; a `setval` is not rolled back, which at worst leaves a sequence
  ahead), and a restore that fails changes no chat row.
- **Staging schemas never outlive a restore.** The staging schema holds password hashes and chat rows, and is
  dropped when the restore ends, however it ends. A restore that crashed before that leaves it behind, so every
  chat, library and vault restore first takes a session advisory lock (`lockStagedRestore`), which serializes
  restores across every Quark process on the database, and then drops every `quark_restore_*` and
  `quark_vault_restore_*` schema in the database. No staging schema exists outside the lock, so the sweep never drops
  one in use, and a crashed process's lock goes with its session. A leftover owned by another database role, from
  another Quark on the same database, cannot be dropped by this one: it is logged and left for its owner, and the
  restore goes on (#5182).
- **The checks hold until the commit.** The transaction that checks and copies first locks `users`, `groups` and the
  tables it restores against other writers (`lockRestoreTables`, `SHARE ROW EXCLUSIVE`; the vault restore locks
  `users` and its two tables). It waits for writes already in flight and then sees them, so no account is renamed and
  no message or item is saved between the checks and the copy (#5182). Reads go on, and a write waits for the restore.
- **Same accounts only.** Rows come back with their ids and their `user_id`s exactly as the dump holds them: server,
  channel, key-version and message ids unchanged, because a ciphertext is bound to its channel id and key version,
  message ids are what paging walks, and a key grant's signature covers its recipient's user id. So a backup account
  is the account here with the same id and the same username. When an account here has the id of a different
  account in the backup, or the username of one with another id, or is the backup's account but still `pending`
  approval (approving it would hand someone's chat to whoever registered under that name), the whole restore is
  refused with `ErrBackupAccountMismatch`, a 409 naming the backup's usernames (the first
  five, then a count, as for groups). A `disabled` account is a real account an admin
  switched off, and matches. An account deleted and made again with the same id and username cannot be told
  apart from the old one, and is taken as it: only one made again under another id, or renamed, is refused. Every
  backup account counts, whether or not it has rows.
- **Same groups only.** `users` and `groups` are the only tables outside the restore the restored rows point at; the
  catalog shows no other foreign key, and the only other ids are pseudonyms and event payloads, which carry the
  group's or account's name and grant nothing. A channel shared with a group (`chat_channel_members.group_id`) goes
  back onto the group here with the same id and the same name. When a group a restored row names has its id or its
  name on a different group here, the restore is refused with `ErrBackupGroupMismatch`, a 409 naming the backup's
  groups. A group no restored row names does not count: nothing restored is shared with it, so it changes no one's
  access.
- **An account deleted since the backup** (its id is no account here) is reported in `UnmatchedUsers`, and its rows
  go the way deleting it here would have taken them, read from each foreign key's `ON DELETE`: a message, channel or
  event keeps no author (`SET NULL`), and its memberships, reactions, poll answers, attachments and chat key are left
  out. A row whose parent was left out goes with it (`pruneOrphans`), and so does a membership of a group this Quark
  does not have.

A restored account's chat identity replaces the one a sign-in on the new install generated, so the user unlocks it
with the password or recovery phrase they had when the backup was taken. Once the restore commits, every channel's
members are sent `chat_channel_changed` (`chat.PublishChannelsChanged`): open clients reload their channels, and
`WatchKeyNeeds` asks the key holders to hand out any grant a member lacks.

### Restoring the vault

`ImportVault` (`importPostgresVault`, #4002) restores `vault_keys` and `vault_items` without writing the backup's rows
straight into the live tables. It creates a staging schema (`quark_vault_restore_<random>`) with empty copies of
`users`, `vault_keys` and `vault_items`, restores the dump's rows into it, checks them, copies what passes into the
live tables in one transaction, and drops the staging schema. A restore that is refused or fails changes nothing.

- **It restores only while no account has a vault item** (`ErrVaultNotEmpty`, a 409).
- **A vault goes to the account whose username is the backup's, letter for letter**, the lookup sign-in makes. There
  is no other identity that survives a move to new hardware, so nothing is guessed: `Carol` on the new Quark is not
  `carol` in the backup. A backed-up vault with no such account refuses the whole restore (`ErrVaultAccountMissing`,
  a 409 naming every such username). It is not skipped, because once any vault has items a second restore is
  refused, and the skipped vault could never come back. An admin adds the accounts, with any password, and restores
  again; one nobody wants back can be deleted afterwards, which deletes its vault. A backup account with no vault
  and no account here only comes back in `UnmatchedUsers`.
- **A vault key is never replaced** (quark-project#267). A backed-up vault whose account here already has a vault key,
  even one with no items, refuses the whole restore (`ErrVaultKeyExists`, a 409 naming every such account). A session
  open on that account would otherwise go on sealing items under a key that no longer exists. The account can delete
  its empty vault (`DELETE /vault`) and the admin restores again. The insert is a plain `INSERT`.
- **Items need their key.** Backed-up items for an account whose key row is not in the backup refuse the whole restore
  (`ErrVaultBackupInvalid`, a 400 naming the accounts).
- A matched account's vault key and items come back byte for byte, the items under their old ids.
- `restoredAccounts` names every account that got a vault back, and each is sent `vault_changed`.

**Which password opens a restored vault.** The wrapped key carries the salt it was derived over (`salt_pw`), and
the app unlocks over that salt, so a restored vault opens with the password its account had when the backup was
taken, whatever the account signs in with now. A new install derives every account's auth salt from a secret of its
own, so on new hardware every restored vault is in that state, and `backupPasswordAccounts` names those accounts. The
recovery phrase of backup time does not get them back in: `/auth/recover` checks the account's recovery key on this
Quark, and its phrase wrap is kept but nothing opens it yet. Re-wrapping such a vault under the account's current
password, once the old one has opened it, is the app's to do.

The restore copies only the wrapped keys and the items into the live tables, never the accounts' auth salts, auth key
hashes or recovery key hashes, though the dump holds them. Copying those would let a restore bring the old password
and phrase back as sign-in credentials.

<!-- cspell:ignore HMAC -->

### Restoring albums and favorites

`ImportLibrary` restores the library tables (`libraryTables`: `photo_albums`, `photo_album_items`,
`photo_album_exclusions`, `photo_favorites`, `photo_visibility`, `photo_tags`, `photo_tag_items`, `photo_captions`,
`photo_key_frames`, `user_settings`, `photo_backup_devices`, `photo_backup_uploads`, `photo_imports`, `computer_backups`) from the dump
through the same staged restore as the chat (`restorePostgresTables`), onto the same accounts: a mismatched or pending account,
as for the chat, refuses the restore with `ErrBackupAccountMismatch`, a 409, and a deleted account's albums, favorites, marks, tags,
key photos, settings and photo backup devices are left out and its username reported in `UnmatchedUsers`.

- **It restores only onto an empty library.** If any account has an album of its own, a favorite, an archived or
  private photo, a tag, a caption or a key photo, the restore is refused with `ErrLibraryNotEmpty`, a 409; there is
  no merge. The empty system Favorites album each account starts with does not count: `DELETE FROM photo_albums`
  clears it before the rows are restored, so every album keeps its id, which its items and its sub-albums name.
- **Rows keep their `user_id`s and drive serials.** A row naming a drive serial is restored as it is; no serial is
  rewritten. `UnattachedDriveItems` counts the restored favorites, album items and archived or private marks whose
  drive is not attached when the restore ends (`StorageService.GetManagedRoots`). Built-in storage is the serial `""`
  on every Quark.
- **Per-account rows are replaced.** An account's `user_settings` row, and a `photo_imports` row it has both here
  and in the backup (same photo), become the backup's. A backup row whose id a kept live row already has is given a
  new id, and the rows pointing at it follow (`renumberCollidingIDs`).
- **A phone backup device here wins.** A `photo_backup_devices` row an account has both here and in the backup (same
  client id) keeps the live row and its `photo_backup_uploads`, and the backup's row and uploads are dropped
  (`keepKeys`). The uploads are what the phone has already sent; the live ones are newer than the backup, and
  replacing them would lose what the phone recorded since and make it send those photos again. A `computer_backups`
  row (#5579) keeps the live one the same way, since it is the newer report.

### Which tables a snapshot carries

Every table: the dump is the whole database. A table a migration adds is in the next snapshot with no change to
`pkg/backup`. Only the tables `chatTables`, `vaultTables` and `libraryTables` name come back through a restore route; a
table holding per-account photo data that should come back with albums and favorites joins `libraryTables`, and the
`occupiedSQL` check that guards the restore, in the change that adds it.

## Restoring onto a replacement Quark

When the Quark that wrote a backup drive is gone, a Quark with no account restores the household from the drive
(`drive_restore*.go`, designed in [`docs/design/backup-drive-restore.md`](../design/backup-drive-restore.md)).

- **The Backup Key.** `EnsureBackupKey` writes 16 random bytes to `backup-recovery.key` in the data directory,
  `0600`, beside `restic.key` and like it in no snapshot and no database dump. Each byte names one of the 256
  recovery-phrase words (`authutil.WordsFromBytes`), and the 16 words joined by single spaces are the password of a
  second restic key slot. Every `SnapshotBackup` that completes enrolls it (`enrollBackupKey`, `restic key add`) and
  writes `backups/quark-backup.json`, a descriptor that names nobody and holds no key material: the format version,
  the Quark's release, the time of the last backup, and whether the slot is there. Enrolling is best effort and never
  fails the backup. An admin reads the words back with `POST /storage/backup-key`, after confirming a password. The words reach restic on its
  standard input (`ExecResticRunner.AddKey`, shared with the off-site bucket's recovery key), never in a file. An
  off-site copy is not enrolled: the bucket has the recovery key its setup asked for.
- **Read-only until restored.** While the Quark has no account, `watchUsbDevices` mounts through
  `storageutil.AutoMountDeviceForRestore`: read-only, and a drive that holds `backups/restic/config`
  (`HoldsQuarkBackup`) stays that way with no data directory created on it. Any other drive is mounted again as
  usual. Reading goes through `ResticReader` (`ExecResticRunner.ReadOnly`), which passes `--no-lock` on every
  command and has no command that writes.
- **Finding and checking a drive.** `ListRestoreDrives` sorts attached drives into `restorable`, `no-backup-key`
  (a repository from before Backup Keys) and `legacy` (a folder backup from before restic) from the descriptor and
  the directory layout alone. `InspectDriveRestore` unlocks the repository with the typed words, written only to a
  `0600` file under `<data dir>/tmp` that is removed when the call returns, and checks everything a restore depends
  on: a complete run exists, its dump is whole and its MAC matches a key derived from the dump's own
  `authSaltSecret` (`checkDumpSelfBinding`), the dump's schema is no newer than this build
  (`db.InspectDriveRestoreDump`), it holds an admin, and the files fit (`checkRestoreSpace`). It writes nothing.
- **The restore.** `StartDriveRestore` makes the same checks again, then `db.ApplyDriveRestoreDump` loads the dump
  into a scratch schema at the dump's own migration version, migrates the scratch schema forward, and in one
  transaction on the live schema locks `users`, refuses if an account exists, and copies every table across. The
  tables in `driveRestoreSkippedTables` (sessions, sign-in lockouts, jobs, upload sessions, the search index) stay
  empty. In the same transaction it marks every backup drive's schedule `PausedByRestore`, queues the
  `drive-restore` job and records the restore under the `driveRestore` setting. The Backup Key becomes this Quark's
  `backup-recovery.key`.
- **Copying the files.** The `drive-restore` job streams each drive's files out of the snapshot as a tar
  (`restic dump --archive tar`) straight into `vfs.Write` with `IfNoneMatch: "*"`, so it never holds a file in
  memory, never overwrites one, and picks up where it stopped when it is retried after the drive was unplugged. A
  source drive that is not attached is copied into a folder on built-in storage or left on the backup drive, as the
  request chose.
  The chat's attachment ciphertext follows, into the data directory, and is counted in the restore's size and its
  free-space check but not in the count of files copied.
- **Refusals.** Every reason a restore is turned away is a `DriveRestoreRefusal`: an HTTP status, a `code` the app
  switches on, and a sentence in plain words. `backup_unreadable` lists the earlier runs that can be tried,
  `backup_from_newer_version` names the release that can read the drive, and `not_enough_space` carries both sizes.
- **Afterward.** A scheduled backup or check never starts on a paused schedule, and saving a schedule clears the
  mark. A backup this Quark starts onto a drive it holds no key for fails with `ErrForeignBackupDrive` and changes
  nothing on the drive.

## Binding a backup to this Quark

Restore checks the drive's role and the run, and neither says who wrote the dump. So a snapshot binds
`postgres_backup.dump` to the Quark that wrote it (#4010), and a restore refuses a dump this Quark did not write,
changes nothing, and says why (`ErrBackupNotFromThisQuark`, a 400).

- **The MAC.** Beside the dump a snapshot writes `postgres_backup.dump.mac`: the hex of HMAC-SHA256 over the file's
  name, a NUL, and its bytes. The key is HKDF-SHA256 over the install's salt secret (`settingsutil.AuthSaltSecretIn`,
  the 32 random bytes in the `authSaltSecret` settings row that already key `/auth/salt`), with its own label. HKDF
  rather than `HMAC(secret, label)`, because `/auth/salt` answers `HMAC(secret, username)` for any name asked. No new
  table, no new dependency, and no new secret to lose. The settings row is itself in the dump, so the MAC rests on
  the repository's encryption: without `restic.key` nobody reads the secret out of the dump, or writes a snapshot
  into the repository.
- **A dump with no MAC is refused** (quark-project#267): every snapshot this Quark writes carries one.
- **What it does not cover.** The key is this install's. A Quark rebuilt on new hardware has a new salt secret and
  refuses the bound dumps of the one it replaces; a bundle (`quark bundle export`) carries the settings rows, secret
  included, so a Quark moved by bundle keeps restoring its own snapshots, provided `restic.key` comes along.

`ExportDatabaseDump` and `ExportPostgres` on their own write an unbound dump and remove a stale MAC; only
`SnapshotBackup` binds.

What each kind of backup restores onto:

| Backup                                       | Restores onto                                            |
| -------------------------------------------- | -------------------------------------------------------- |
| a run's drive files                          | any Quark that holds the drive's `restic.key`            |
| a run's `postgres_backup.dump`               | the Quark that wrote it: chat, vault, albums and favorites |
| a `pg_dump` taken by the operator            | PostgreSQL, by hand ([Running Quark in a container](../container.md#backup-and-restore)) |
| a bundle (`quark bundle export`)             | a new, uninitialized install ([Moving a whole Quark to a new install](bundle.md)) |

## Backup reminders

An admin is reminded when no backup drive holds a complete run (`backup_due`) or when the newest run on any of
them is 30 days old (`backup_stale`). There is no notifications table and no worker. The reminder is worked out
when it is asked for, and it follows the runs like the protection status does:

```mermaid
flowchart LR
    repo[("backups/restic repository<br/>on each backup drive")] -- "RefreshRunCache:<br/>scan, backup, delete" --> cache[("settings rows<br/>backupRuns:&lt;serial&gt;")]
    client["client"] -- "GET /api/v1/notifications" --> list["notificationutil.List"]
    cache -- "LastSnapshot" --> list
    prefs[("the caller's user_settings row<br/>disabledNotifications")] --> list
```

1. The record is the runs. Every scan of an attached backup drive, every completed snapshot, and every deleted run
   rewrites that drive's `backupRuns:<serial>` row from its repository (`backup.RefreshRunCache`; see
   [How protected the files are](#how-protected-the-files-are)). `backup.LastSnapshot` reads the row of every
   drive with the `snapshot-backup` role and returns the newest `completedAt` among them, so a drive that is away
   still counts, a drive that loses the role stops counting, and deleting the last run brings
   `backup_due` back. A failed backup leaves no run and changes nothing. Every instance on the database reads the
   same rows.
2. `GET /api/v1/notifications` (`v0_notifications`) reads the caller's own settings and calls
   `notificationutil.List`. A caller who is not an admin gets an empty list. An admin gets `backup_due` when no
   backup drive holds a run, `backup_stale` when the newest run is at least `notificationutil.BackupStaleAfter`
   old, and nothing otherwise. A type the caller listed in `disabledNotifications` (`PUT /api/v1/settings/me`) is
   left out.
3. No event announces a notification. The list changes when a backup completes (`backup_completed`), when a run is
   deleted (`backup_deleted`), when a check finishes (`backup_checked`), when the caller saves their own
   settings, and as time passes, so a client asks again on those.

An admin also gets one `backup_check_failed`, with `deviceSerial` and `checkedAt`, for each backup drive whose
`backupCheck:<serial>` row ([Scheduled checks](#scheduled-checks)) says its last check failed. It clears when a later
check passes, and a drive that is away keeps it.

Because the list is derived, a reminder cannot repeat or pile up, and it is gone as soon as a backup completes.
That covers the coalescing and rate limiting these two types need. A type that reports a one-time event, such as
a calendar reminder, will need stored notifications; that belongs to the epic (#1145).

Push delivery is #1150. The `lastSnapshotBackup` rows and the `last-snapshot-backup` file that recorded the time
apart from the runs are gone: migration 048 deletes the rows, and a Quark that last backed up before the restic
repository reads as never backed up until its next snapshot ([Older snapshots](#older-snapshots)).

<!-- cspell:ignore libexec protectionutil sda smartctl statfs -->

## How protected the files are

`GET /api/v1/storage/protection` reports how protected each drive's files are, worked out from the roles, the
connected drives, and what the backup drives' runs hold. `protectionutil.Status` takes what the handler has
already loaded, and it does not open the database or the filesystem.

Drives come in two kinds:

- A **data drive** is every connected drive whose role is not `snapshot-backup`: built-in storage, the
  default-storage drive, and unassigned drives. Its files are what needs protecting.
- A **backup drive** is every `snapshot-backup` drive, connected or not. It holds copies.

**Copies come from the runs** (#4037, #4044). A backup drive's copy of a data drive is its newest run whose `meta:`
tag's `drives` names that data drive's serial, dated by the run's `completedAt`. A backup that did not finish wrote
no snapshot, so it never counts. The handler asks `backup.DriveCopies` for each backup drive:

- An attached backup drive is scanned on every request (`ListRuns`, which runs `restic snapshots`), and the scan
  rewrites the settings row `backupRuns:<serial>` with what it found, an empty list included
  (`backup.RefreshRunCache`). A snapshot rewrites the row once its run is in place, and deleting a run rewrites it
  too.
- A backup drive that is away (it holds the role and has no files namespace) answers from that row, so the data
  drives it backed up keep their copies while it is unplugged. A drive never scanned has none.
- A scan that fails is logged and answered from the row, which it leaves as it was, so one unreadable drive does not
  fail the status of every other.

The row is only a cache: whenever the drive is attached, its repository wins, so a snapshot forgotten outside the app is
gone from the status on the next read. There is no table and no migration. The job rows are not
read.

A backup drive's copy of a data drive counts when all of these hold:

- the backup drive's health verdict is not Replace soon. Watch and Unknown still follow the other rules;
- the Quark's last check of the backup drive did not fail after the copy was made
  ([Scheduled checks](#scheduled-checks)); a copy made after a failed check counts until it is checked;
- the copy finished inside 30 days (`protectionutil.StaleAfter`, the same window as `backup_stale`);
- the backup drive is on a different physical disk from the data drive. A copy on built-in storage protects a USB
  default-storage drive, and never built-in storage's own files.

Two partitions of one backup disk count once per data drive; the newer copy is the one that counts. The whole-disk
key comes from `Device.DevicePath`: `/dev/disk3s5` and `/dev/disk3s1` share `disk3`, and `/dev/sda1` and
`/dev/sda2` share `sda`. An empty `DevicePath` stands alone, which is also how an unplugged drive is grouped,
because its path is not available until it is attached. A copy that does not count carries one sentence saying why:
stale, failed its last check, same disk as the drive, same disk as another copy, or on a Replace soon drive.

| Level (chip wording) | Meter wording | A data drive with                              |
| -------------------- | ------------- | ---------------------------------------------- |
| `unprotected`        | Unprotected   | no counting copy: the chip reads Not backed up |
| `basic`              | Basic         | one counting copy: Backed up Nov 2 · Backup A  |
| `protected`          | Protected     | counting copies on two or more different disks |

The whole Quark's `level` is the weakest data drive's, and `sentence` is written from that drive ("Photos has no
recent backup. Back up onto your backup drive."). `nextStep` is `start-backup` when some backup drive that is not
Replace soon, not on the weakest drive's disk, and not already counted for it could add a counting copy;
`assign-backup-role` when none can; and `keep-one-elsewhere` when every data drive is protected. Offsite is not
tracked.

The response lists `dataDrives`, each with its level and its copies newest first (backup drive, date, whether it
counts, why not), and `backupDrives`, each with its state, the data drives it `holds`, its `newestCopy`, and its
`lastCheck` (`checkedAt`, `passed`), null when it was never checked. `copies` is how many copies of the weakest data
drive count, and `lastCheckedAt` the oldest last check of the drives holding them, null when there are none or one
was never checked. Every signed-in account may read the status. A backup drive's state is the first of
these that applies:

| State       | When                                                                                          |
| ----------- | --------------------------------------------------------------------------------------------- |
| `retired`   | its health verdict is Replace soon; none of its copies count                                  |
| `receiving` | a snapshot backup onto it is pending or running                                               |
| `away`      | it holds the role and is not connected; its copies still count from its cached scan          |
| `no-copies` | it holds no copy of any drive                                                                 |
| `current`   | it holds a copy inside 30 days of every data drive on another disk                            |
| `behind`    | a data drive on another disk is missing from it, or its copy is older than 30 days or failed its check |

There is no live mirror: the `SyncWorker` that copied built-in storage onto a USB default-storage drive (#2791) went
with #4686, and only snapshots count.

The device list (`GET /api/v1/storage/devices/status`) carries `activeBackupJobId` on a backup drive with a pending
or running backup, and the backup job's status carries `targetName`, `sourceNames`, and `currentSource`, so every
open client can show and follow a backup it did not start. When a snapshot backup completes or fails,
`SnapshotBackup` publishes `backup_completed` or `backup_failed`, and when a run is deleted,
`backup_deleted`, and `CheckDueBackups` publishes `backup_checked`. An open client loads protection status again on each, and the drives' runs on `backup_completed`
and `backup_deleted`.

## Backup state machine

Drives split into two roles. A data drive (built-in storage, the default-storage drive, any other drive that is
not a backup drive) is backed up or not. A backup drive holds copies and is current or behind. The whole-Quark
level is the weakest data drive's, and the running state comes from the server rather than the tab (#4037). Every
state is read from the backup drives' runs, so deleting a run moves a drive back as surely as a
backup moves it forward.

```mermaid
stateDiagram-v2
  state "Storage tab" as Tab {
    state "Each data drive (built-in, main storage, other drives)" as DataDrive {
      [*] --> NotBackedUp
      NotBackedUp : Not backed up
      OneCopy : Backed up Nov 2 · Backup A
      TwoCopies : Protected · Nov 2
      NotBackedUp --> OneCopy : a backup onto a drive on another disk completes
      OneCopy --> TwoCopies : a backup onto a second disk completes
      OneCopy --> NotBackedUp : the copy passes 30 days, its drive is retired, or the runs holding it are deleted
      TwoCopies --> OneCopy : one copy passes 30 days, its drive is retired, or the runs holding it are deleted
    }
    --
    state "Each backup drive" as BackupDrive {
      [*] --> NoCopies : Set Role to Backup drive
      NoCopies : no-copies · No copies yet
      Receiving : receiving · Copying Photos onto Backup A · 42%
      Current : current · Holds copies of every data drive · Newest Nov 2
      Behind : behind · Back up onto this drive to bring it up to date
      Away : away · unplugged, its copies count from its last scan
      Retired : retired · Replace this drive soon
      NoCopies --> Receiving : Back up onto this drive, Back up now, or its schedule comes due
      Behind --> Receiving : Back up onto this drive, Back up now, or its schedule comes due
      Current --> Receiving : Back up onto this drive, Back up now, or its schedule comes due
      Away --> Receiving : plugged back in while its schedule is due
      Receiving --> Current : completes
      Receiving --> NoCopies : fails, or is short of space, with no run on the drive
      Receiving --> Behind : fails, or is short of space, while a copy is missing or stale
      Current --> Behind : 30 days pass, a data drive is added, or a run is deleted
      Current --> NoCopies : its last run is deleted
      Behind --> NoCopies : its last run is deleted
      Current --> Away : unplugged
      Behind --> Away : unplugged
      Away --> Current : plugged back in, still fresh
      Away --> Behind : plugged back in, stale
      Current --> Retired : health turns Replace soon
      Behind --> Retired : health turns Replace soon
    }
    --
    state "Whole Quark = weakest data drive" as Quark {
      [*] --> QUnprotected
      QUnprotected : Unprotected · a data drive has no counting copy
      QBasic : Basic · every data drive has one counting copy
      QProt : Protected · every data drive has two, on different disks
      QUnprotected --> QBasic : last uncovered drive backed up
      QBasic --> QProt : second backup drive catches up
      QProt --> QBasic : a copy ages out or its run is deleted
      QBasic --> QUnprotected : a copy ages out, its run is deleted, or a data drive is added
    }
  }
  classDef good fill:#e7f3ec,stroke:#2f6b4f,color:#123323
  class TwoCopies, Current, QProt good
```

- A data drive's card carries a chip with its own state, which opens to one line per backup drive's copy and the
  reason a copy does not count. It has no backup button: the data drives are copied by backing up onto a backup
  drive.
- A backup drive's card never carries a protection badge. It says what the drive holds ("Holds copies of Built-in
  storage, Photos. Newest Nov 2.") and offers **Back up onto this drive**, **Verify**, **Restore files**,
  **Restore vaults**, **Restore chat** and **Restore albums and favorites**. For an admin it also lists the drive's runs, collapsed at first ("2 backups · newest Nov 2"),
  each with its time, size and drives and a delete action. An away drive has no card, because the device list has
  only connected drives; its copies still show on the data drives' chips.
- The protection card keeps the whole-Quark meter and sentence and gains **Back up now**, which starts a backup onto
  every connected backup drive that is not receiving or retired. The "Back up this Quark" reminder links to the
  Storage tab, where that button is.
- The progress shows on the receiving backup drive's card and names the drives. It clears when the backup finishes,
  and the result stays as the card's state. A backup started in another tab or by another admin is found through
  `activeBackupJobId`, so its progress shows and the drive actions are disabled everywhere.
- A failed backup is a snack bar, not an error kept on the backup drive's card; the drive goes back to the state its
  runs give it. A backup that failed for lack of space shows the Quark's sentence, and any other failure says the
  backup didn't finish without its diagnostic.
- A backup drive with a schedule moves to Receiving on its own when the schedule comes due, and an away drive does
  the moment it is plugged back in while due ([Scheduled backups](#scheduled-backups)). A Replace soon drive never
  does.

### Where the build differs from the issues

- **Copies are read from the runs, not recorded per source** (#4037 decision 1). The
  `lastSnapshotBackup:<target>:<source>` rows were never shipped: #4044 made the runs the truth, with the
  `backupRuns:<serial>` cache for drives that are away.
- **A data drive has no Backing up state of its own** (#4037). The progress is on the backup drive's card only.
- **"Assign the backup role" never offers the main storage drive**, so with no other drive attached the step has no
  button.
- **A backup drive's card says "Newest Nov 2"** after what it holds, where #4037 proposed "Newest copy written".
- **A delete is refused while any backup onto the drive is pending or running**, not only for the run being
  written (#4044). It is also refused for a run a restore is reading.
- **Nothing prunes.** #4044's pruning went with the folder layout in #4686.
- **The older layouts are not read** (#4032 left the choice open). See [Older snapshots](#older-snapshots).

## Drive health

Every managed drive gets a verdict on `GET /api/v1/storage/devices/status`, in `health` on each device. The
verdict is `healthy`, `watch`, `replace-soon`, or `unknown`, and `reason` is one sentence. `unknown` is what a
failed read returns, including when the health tool is not installed. A failed read is never `healthy`.

On Linux the read goes to udisks2 over D-Bus (`pkg/util/storageutil/udisks2.go`): the ATA or NVMe SMART
attributes of the drive behind the device. When udisks2 is not reachable every drive is `unknown` with a reason
that says the health tool is not installed; the device list still loads. A drive udisks2 answers for without
SMART, such as a USB bridge that rejects SATA passthrough, is `unknown` too. On macOS the verdict comes from the `SMART Status` line of
`diskutil info`: Verified is healthy, Failing is replace soon, and Not Supported or a missing line is unknown.

Age is power-on hours, not a manufacture year. A drive with 40000 hours or more is `watch`, and the sentence
says it is heavily used. Reallocated sectors are `watch`. Sectors waiting to be reallocated, a failed SMART
status, or a solid-state drive that has used up its rated life are `replace-soon`.

`health` is nil until the device list reads it, then cached for 15 minutes. `worseThanDefault` is set when a
drive's verdict is worse than the current default-storage drive. The order is healthy, then watch, then
unknown, then replace soon.

Assigning `default-storage` or `snapshot-backup`, and starting a snapshot backup onto a drive that already has
that role, refuses a `replace-soon` drive with 409 unless the body sets `acknowledgeHealth`. Watch does not
block. Unknown does not count as healthy and does not block. Switching default storage onto a drive in worse
health than the current one uses a stronger 409 sentence. Acknowledging leaves files already on the drive in
place. A snapshot writes only into the restic repository under `backups/restic`, and it does not touch anything
outside it ([The run lifecycle](#the-run-lifecycle)).

Any later format or erase of a drive has to use this same acknowledgment. A `replace-soon` drive must not be
wiped, or chosen as the only remaining copy, without the caller passing it.

## The off-site copy

One encrypted copy can also live outside the house, in an S3-compatible bucket the household chooses and pays its
provider for directly: Backblaze B2, Cloudflare R2, or any other S3-compatible service
([Off-site backup](../design/offsite-backup.md), phase 2). It is off until an admin sets it up, and Autobutler
hosts nothing.

It is the same snapshot a backup drive gets, written by the same `snapshot-backup` job. The job's target is
`offsite-cloud` (`backup.OffsiteSerial`) instead of a drive's serial, and its restic runner is an
`ExecResticRunner` whose `Repository` is `s3:<endpoint>/<bucket>` (`pkg/backup/offsite_restic.go`). restic reads
the files and the database dump from disk and uploads encrypted packs as it goes; nothing is staged whole. The
job has a lane of its own, so a first upload that takes many nights never holds up a backup drive.

**Keys.** The repository has two restic keys:

- the Quark's device key, `<data dir>/restic.key`, which lets scheduled copies run unattended; and
- the household's **Backup Recovery Key**, 16 words of the recovery phrase word list, made on the admin's device
  during setup and added with `restic key add`. It reaches restic on standard input and is never written to the
  Quark's disk, a log, or the database. `restic -r s3:<endpoint>/<bucket> snapshots` with those 16 words, one
  space apart, opens the copy on any computer.

The provider holds ciphertext only. A bucket that already holds a repository the device key does not open is
another Quark's, and setup refuses it.

**Access keys.** The bucket's key ID and key are sealed with AES-256-GCM under a key derived from
`<data dir>/secrets/offsite-creds.key` (0600) and stored in the `offsiteTarget:cloud` settings row. The machine
key is in no snapshot, so the database dump inside a copy carries sealed keys that open nothing: a copy never
holds working credentials to itself. After a restore onto new hardware `GET /storage/offsite` answers
`needsAccessKeys`, and the admin enters them again. They reach restic in its environment, never on its command
line, and are scrubbed from anything logged.

**Schedule and speed.** `overnight` copies every night between 01:00 and 06:00 in the admin's time zone and stops
when the window closes; restic skips what is already uploaded the next night, so a long first upload continues
where it left off. `weekly` does the same one night a week, and `daily` copies once every 24 hours at any time.
`restic --limit-upload` holds the upload to 4 Mbps (`gentle`), 25 Mbps (`faster`), or nothing (`unlimited`).
`StartDueBackups` starts the copy when it is due. Old copies are removed by the same retention as a backup
drive's, at most once a week.

**Status and alerts.** `offsiteState:cloud` records the last whole copy, the last failure and why (`sign-in`,
`bucket`, `full`, `unreachable`, `key`, `other`, read from restic's output and never shown as restic wrote it),
and a pause at the window's end. `GET /storage/offsite` derives `waiting`, `copying`, `paused`, `current`,
`behind`, `retrying` or `failed` from it. An admin gets `offsite_backup_failed` after two failures in a row, or
one that trying again cannot fix, and `offsite_backup_stale` once the newest whole copy is 14 days old (35 on the
weekly schedule). Either clears when a copy succeeds.

Not built yet: the off-site copy does not count toward [How protected the files are](#how-protected-the-files-are),
has no scheduled `restic check`, cannot be restored from in the app, and the Backup Recovery Key is not yet added
to backup drives.

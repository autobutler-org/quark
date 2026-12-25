# Multi-instance audit

Everything one Quark process keeps in memory or on its own disk, and what goes wrong with each when a second
instance serves the same install. This is the audit #2972 asked for, in support of #2964 (several instances on
one database and one file store). It is the multi-instance counterpart of [capacity](capacity.md).

The question asked of every row: **if a different instance served the next request, what would go wrong?**

**Short version.** Quark used to assume it was the only process in four places that destroy data, and all four are
now fixed: startup used to reset the database when the recorded schema version was dirty or unknown to the binary
(D1, D2), and since #3127 it refuses to start instead; a vault password change used to re-key every entry and
re-unlock only the instance that served it (S4), which went with the server-side vault crypto in #3456; file
version history now layers a PostgreSQL advisory lock behind its in-process mutexes (S5, #2967); and startup and
shutdown used to empty `<data dir>/tmp` for every instance (F1), which #2968 scoped to `tmp/<instance id>/` with a
24 h stale-sibling reaper.

After that, the largest remaining group is the event bus and every cache hanging off it; upload sessions, download
tokens, login lockouts, display sign-in codes and phone connect codes now live in PostgreSQL (#2967), and
sessions, job claiming, settings and most row-level work are already safe in the database.

## Method

- Read from the code at `16f988b9` (tag `archive/saddle/integration`; `main` was `7edb427d`). Every row cites the line it
  was read from. **Nothing here was checked by running two instances** when it was written. Since #2971,
  [`test/multiinstance`](../../test/multiinstance/README.md) runs two on one PostgreSQL and one files directory in
  CI, with a case for each sub-issue's "done when"; a case whose fix has not landed is marked known broken there.
- Read line by line: `deputil`, `internal/server` (boot, middleware, routes, content indexer), `internal/db`
  (hand-written files), `internal/install`, `cmd/quark`, `eventbus`, `jobutil`, `fileversionutil`,
  `ratelimitutil`, `settingsutil`, `usersettingsutil`, `requestlogutil`, `healthutil`, `iosemutil`, `uploadutil`
  (session store), `downloadutil`, `vaultcrypto`, `remoteutil`, `tlsutil`, `thumbnailutil`, the write and move
  paths of `pkg/vfs` and `storageutil`, most of `pkg/backup`, and the client's events, upload, download, vault
  and jobs services.
- Swept by grep for `sync.*`, `atomic.*`, goroutines, tickers, package vars, temp files and data-dir paths, with
  each hit read in context but not every line: `chatutil`, `authutil`, `albumutil`, `grouputil`, `calendarutil`,
  `photoutil`, `videoutil`, `bookutil`, `pptxutil`, `xlsxutil`, `sshutil`, `hostnameutil`, `aptutil`,
  `repairutil`, and the bodies of the storage detectors. A "no state" verdict for those rests on the sweep.
- Not verified: whether the web build emits a service worker (`internal/server/public/` is a stub in the
  worktree), and the hard-link and rename semantics of any particular network share.

Columns: **Bad** is the worst outcome (data loss, security, wrong data, failed request, wasted work, or safe).
**Issue** is the #2964 sub-issue that covers the row, or **uncovered**. "(unnamed)" means the row falls in that
issue's scope but its text does not mention it. Rows that are PostgreSQL porting work rather than
multi-instance work point at #2955.

## Database, migrations and startup

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| D1 | `internal/db/database.go` (`initSchema`); `internal/db/migration_state.go` (`classifyMigrationState`) | A `dirty` row in `schema_migrations`. Fixed in #3127: startup no longer resets on it. It refuses to start, changes nothing, and the error carries the repair | golang-migrate marks the version dirty in its own transaction before each migration body. An instance booting while another migrates sees `dirty` and exits; its supervisor starts it again once the migration is done | failed request | #3127 | Wait out a migration in progress instead of exiting (D3) |
| D2 | `internal/db/migration_state.go` (`classifyMigrationState`) | A recorded version above the binary's highest. Fixed in #3127: it refuses to start and changes nothing. Only a database stamped under the numbering from before #1758 is replaced, and that one is renamed aside, not emptied | Release N starting against a schema migrated by N+1, during a rollout or a rollback, exits with an error naming the build to install | failed request | #3127 | A version above the binary's highest means stay unready, within a stated skew |
| D3 | `internal/db/database.go:72-112` | `m.Up()` on every `ConnectToDatabase`. The sqlite driver's `Lock()` is an in-process flag | Two instances starting together both migrate; the loser fails on a non-idempotent statement and leaves `dirty` set, and every later start refuses until it is repaired by hand (D1) | failed request | #2970 | Advisory lock around the migration step, or a one-shot `migrate` step before the rollout |
| D4 | `internal/db/reset.go` (`ResetDatabase`); caller `authutil.DeleteAccount`; `pkg/util/resetutil` | Factory reset. Fixed in #3085: the drop and the re-migration are one `BEGIN IMMEDIATE` transaction that also issues a new install id (`install` table), a files-only or devices-only reset rotates the id, and every instance polls it (`resetutil.Watch`) and restarts on a change | Other instances wait on the lock or fail busy, then restart within the poll interval. The files directory is still removed outside any lock, so a request on another instance can fail mid-removal | failed request | #3085 | Push the reset over the relay (#2965) instead of polling |
| D5 | `internal/db/connect.go:15-23` | The main database is the SQLite file `<data dir>/quark.db` | Several hosts opening one SQLite file over a network mount depend on that share's locking | data loss | #2955, #2968 | Multi-instance mode requires PostgreSQL and refuses SQLite |
| D6 | `internal/db/connect.go:78-104` | `sharedQueries` pins one `*sql.Conn` for every sqlc query and strips cancellation | Not a correctness guard: `BeginTx` callers already use the pool. On PostgreSQL a dropped pinned connection is never replaced, so the instance fails every query until restart | failed request | #2955 | Pool with normal contexts on PostgreSQL; keep the pin for SQLite |
| D7 | `internal/db/dsn.go:47` | `busy_timeout(5000)`, no `journal_mode`, timestamps compared as text | Rollback journal: any writer blocks readers in other processes; 5 s then `SQLITE_BUSY` | failed request | #2955 | PostgreSQL DSN, real timestamp columns, `now()` |
| D8 | removed (was `internal/db/connect.go`) | `<data dir>/quark.health.db`. Deleted in #3124: nothing wrote to it outside tests, and its one use was the factory reset. A device that ran a factory reset before then keeps an empty file by that name, which nothing opens | None: no instance opens the file | safe today | #3124 | None needed |
| D9 | `internal/server/middleware/middleware.go:186` | `setupDone atomic.Bool`, cached for the life of the process once true | Converges on its own before setup. After a reset the process restarts (D4), so it lasts at most the poll interval, and in that window it fails closed: auth is demanded on an install with no accounts | safe today | #3085 | None needed |
| D10 | `pkg/util/storageutil/instance.go` (`InstanceID`, `InstanceOwner`); `pkg/util/storageutil/dir.go` (`GetDataDir`) | The instance id is done in #3088: one id per process (`QUARK_INSTANCE_ID`, or a random one) names its tmp directory, and `InstanceOwner`, the id plus a per-start part, names it in `jobs.owner`, `maintenance_runs.owner` and the event relay. Both are logged at startup. The data dir is still derived from the OS user with no override, and there is no instance-local state dir | An owner value traces to one process. "Shared files, private scratch" still cannot be configured: every instance needs the whole data dir on the share. Two processes given the same `QUARK_INSTANCE_ID` clear each other's tmp | design blocker | #3088 | Split the root into a shared data root and an instance-local state dir, and refuse a duplicate id: [`docs/design/instance-id.md`](../design/instance-id.md) |
| D11 | `internal/server/server.go:57-60`, `:242-276` | `repairHomes`: find accounts and groups with no home folder, create folder and row | Two instances booting together race the find-then-create. The comment calls both idempotent; the bodies were not read | wasted work | #2966 (unnamed) | Run under the startup lock |

SQLite-only code that #2955 has to port, listed so nobody mistakes it for multi-instance work: `sqlite_master`
and `pragma_table_info` in `internal/db/database.go:163`, `:207` and `internal/db/reset.go`; FTS5 `MATCH` in
`pkg/util/searchutil/search.go:105`; `datetime('now')` and `IS` as null-safe equality in `sql/queries/jobs.sql`;
raw `?`-placeholder SQL in `pkg/vfs/sqlite_metadata_store.go`; `ATTACH DATABASE` in
`pkg/backup/chat_export.go:141`. One PostgreSQL trap is behavioral: the count-then-change guards that keep one
admin and one channel owner (`pkg/util/authutil/helpers.go:27-51`, `pkg/util/chatutil/helpers.go:297-332`) run
in a default-isolation transaction. SQLite's single writer makes them correct; under `READ COMMITTED` two
concurrent demotions can each see the other as the survivor. Fixed in #3171: each transaction takes a row lock
before it counts.

Every `sql.Open` outside tests: `internal/db/connect.go` (main), `internal/db/migration_state.go`,
`pkg/util/settingsutil/settingsutil.go` (the settings import), and `pkg/backup/table_backup.go` (the chat
and vault backup files). All name the `sqlite` driver. The vault file's went with #3456.

## Events and the caches behind them

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| E1 | `pkg/util/eventbus/eventbus.go:172-178`, `:210` | `Bus.subscribers`, fanned out to in-process channels | A change on A reaches no socket and no subscriber on B. Root cause of E3 through E10 | wrong data | #2965 | Relay between instances and republish locally |
| E2 | `pkg/util/eventbus/eventbus.go:177-183` | `seq atomic.Uint64`, with the promise that a database read after `Seq()` returns `n` reflects every event up to `n` | The promise covers local publishes only. `Seq` is never sent to the client (`json:"-"`, `:161`), so clients cannot be confused by two counters | wrong data | #2965 | Keep `Seq` per instance and restamp each relayed event through the local `Publish`. If a resume token is ever exposed, issue it from the database |
| E3 | `pkg/util/eventbus/eventbus.go:147`, `:154`; `pkg/util/accessutil/accessutil.go:548`, `:597` | `Audience` and job `UserID` are `json:"-"`; `FilterEvent` type-asserts `Data` to Go types | A JSON relay drops the audience and turns `Data` into a map, so chat and job events reach nobody, or everybody if the assertion is loosened | security | #2965 (unnamed) | A wire envelope that carries audience and owner and decodes to the concrete types |
| E4 | `internal/server/api/v0/events/stream_events.go:37`, `:73-82` | Each socket keeps an access snapshot, reloaded only on a locally heard `account_changed`, `access_changed` or `resync` | A share revoked or an account disabled through A leaves B's socket open and filtering with the old snapshot | security | #2965 | Relay these two kinds reliably; treat a relay gap as a resync |
| E5 | `pkg/util/accessutil/accessutil.go:1142-1149`; `pkg/util/deputil/deputil.go:150` | `accessutil.Cache`: per-account LRU versioned by `Bus.Seq`, nothing else invalidates it | Correct for local events, blind to remote ones. Same failure as E4 | security | #2965 | Keep per instance; correct once E2 holds |
| E6 | `pkg/util/indexutil/index.go`; `internal/server/server.go` | `FileIndex`: the `file_index` table since #2956, written by whichever instance heard the event and reconciled by each at boot. `Sync` and `Build` drop the rows of a serial missing from this instance's registry | Every instance searches the same rows, so A's change reaches B's search once A writes it. Every instance still walks the tree at boot, and one that cannot see a drive deletes that drive's rows for everyone, as E8 does | wrong data | #2965 | Run the reconcile and the device sweep on one instance |
| E7 | `pkg/util/fileutil/by_type_cache.go:35-40`, `:25` | `ByTypeCache`: up to 8 whole-tree listings, dropped on local file events, 5 minute maximum age | B's Docs and Sheets listings miss A's changes for up to 5 minutes | wrong data | #2965 | Invalidate from relayed events |
| E8 | `internal/server/content_indexer.go:33-56`, `:163-176` | Content indexer subscriber. `contentDevices.sync` deletes index rows for a serial missing from this instance's registry | Indexes only its own instance's writes. An instance that cannot see a drive deletes that drive's rows for everyone | wrong data | #2965 (deletion unnamed) | Relay events; run the subscriber and the device sweep on one instance |
| E9 | `pkg/backup/backup.go:147`; `pkg/backup/sync.go:17-32`; `internal/server/server.go:91-97` | `SyncWorker`: mirrors file events to the default backup drive, retry queue of 10,000 in memory | Only the instance that served the upload mirrors it, and only if it can see the drive; otherwise skipped with no retry. With a relay, every instance mirrors every event | data loss (in the mirror) | #2965 | One owner, fed by the relay |
| E10 | `pkg/util/chatutil/chatutil.go:1576-1601`; `internal/server/server.go:125` | `WatchKeyNeeds`: scans every channel again on membership events and publishes `chat_key_needed` locally | Key holders connected to B are never asked | wrong data | #2965 (unnamed) | Relay; run on one instance |
| E11 | `pkg/util/eventbus/types.go:36`, `:172` | Per-subscriber backlogs, collapsed to one `EventResync` on overflow | A backlog dies with the process, and there is no "you missed events from another instance" path | wrong data | #2965 | Emit a resync to every local subscriber when the relay reconnects |
| E12 | `pkg/util/eventbus/helpers.go:5-9` | Fixed subscriber ids (`file-index`, `content-indexer`, `sync-worker`, …); a second `Subscribe` under one id replaces the first | Safe today. Reusing them as shared consumer names would make instances evict each other | safe | #2965 (trap) | Keep ids local |

## Jobs and periodic work

`ClaimJob`, `FinishJob`, `UpdateJobProgress`, `RetryJob` and `CancelJob` are single statements guarded on
`status` (`sql/queries/jobs.sql`). No job runs twice from a claim race. The `jobs` table had no owner, heartbeat
or lease column, which was the cause of J1 through J3; #2966 added `owner` and `heartbeat_at`.

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| J1 | `sql/queries/jobs.sql` (`ClaimJob`, `HeartbeatJobs`, `RequeueStaleJobs`, `FailExhaustedStaleJobs`); `pkg/util/jobutil/helpers.go` (`beat`) | Job ownership. Fixed in #2966: a running row names the instance that claimed it (`owner`) and when that instance last said so (`heartbeat_at`, every 10 s). Nothing fails at startup any more. A running job with no beat for 60 s is queued again, or failed as interrupted once it has started three times, and `FinishJob` and `UpdateJobProgress` match only the owner's row | A second instance leaves the first's jobs alone, and a job whose owner is killed is run by another within the lease. A lone instance that restarts waits out the same lease before it reruns what it left | safe | #2966 | None needed. `UpdateJobDetail` is not owner-guarded: a stalled owner can still write a backup's counts until its next beat |
| J2 | `sql/queries/jobs.sql` (`ClaimJob`); `pkg/util/jobutil/helpers.go` (`startNext`) | Lane limits. Fixed in #2966: `ClaimJob` counts the lane's running rows in its own `WHERE`, and the in-memory count only skips lanes this instance has filled by itself | A lane holds its limit across instances. The count is exact on SQLite's single writer; PostgreSQL at READ COMMITTED lets two claims count before either commits | safe | #2966 | Serialize claims per lane when the PostgreSQL backend lands |
| J3 | `pkg/util/jobutil/jobutil.go` (`Cancel`); `pkg/util/jobutil/helpers.go` (`beat`) | Cancel. Fixed in #2966: the owner's heartbeat returns the jobs the database still has it running, and it cancels the context of any other job it holds in memory | A cancel served by B stops A's handler within one heartbeat (10 s) | safe | #2966 | None needed |
| J4 | `pkg/util/jobutil/jobutil.go` (`Run`) | Dispatcher wake. Fixed in #2966: besides the in-process `wake` channel, the dispatcher looks for pending jobs on every heartbeat | A job enqueued through another instance starts within 10 s. It is still not woken by the relayed `job_queued` | safe | #2966 | Wake from the relayed event once #2965 lands, if 10 s is too slow |
| J5 | `pkg/util/jobutil/helpers.go:146-154` | A pending job whose kind is not registered gets a slot of one and fails with `ErrUnknownKind` | During a rollout the old instance claims and fails job kinds only the new build knows | failed request | #2970 (unnamed) | Do not claim kinds this instance does not know |
| J6 | `pkg/util/jobutil/helpers.go` (`finish`); `sql/queries/jobs.sql` (`ReleaseJob`) | Shutdown. Fixed in #2966: a job its instance was running when the dispatcher stopped goes back to `pending` | Another instance picks a drained instance's jobs up on its next poll; a lone instance reruns them at its next start | safe | #2966 | None needed |
| J7 | `internal/server/server.go`; `pkg/util/workerutil/workerutil.go` (`RunPeriodically`) | Session purge every 24 h. Fixed in #2966: a task takes its turn by moving its `maintenance_runs` row forward, which one instance per interval can do | One instance purges per interval. An instance that boots inside the interval skips it | safe | #2966 | None needed |
| J8 | `internal/server/server.go`; `pkg/util/workerutil/workerutil.go` (`RunPeriodically`) | Trash purge, hourly, on the shared trash, then `accessutil.DeleteRows`. Fixed in #2966 with the same `maintenance_runs` turn as J7 | One instance purges per hour | safe | #2966 | None needed |
| J9 | `internal/server/server.go`; `pkg/util/workerutil/workerutil.go` (`RunPeriodically`) | Prune connected devices and finished jobs, hourly. Fixed in #2966 with the same `maintenance_runs` turn as J7 | One instance prunes per hour | safe | #2966 | None needed |
| J10 | `internal/server/server.go:132`; `internal/server/content_indexer.go:117-128` | `backfillContentIndex`: re-extracts every indexable file at every boot, 10 minute cap | N full passes over the shared mount per rollout; upserts are idempotent | wasted work | #2966 (unnamed) | Advisory lock, or a "backfilled at version" marker |
| J11 | `internal/server/server.go:136`; `internal/server/photo_hashes.go:17-33` | `backfillPhotoHashes` at every boot | N instances decode the same photos | wasted work | #2966 (unnamed) | Advisory lock |
| J12 | `pkg/backup/job.go`; `pkg/backup/start_snapshot.go`; `internal/db/migrations/030_backup_jobs.up.sql` | Snapshot backups. Fixed in #3084: a backup is a `jobs` row of kind `snapshot-backup` run by the job queue, its phase and counts are saved to the row's `detail`, and the unique index `idx_jobs_backup_target` allows one pending or running backup per target | Any instance answers the status poll and refuses a second start. A restart leaves the job pending, and it is run again (J1, J6) | safe | #3084 | None needed |
| J13 | `pkg/util/fileutil/delete.go:127-167` | After a delete responds, a detached goroutine publishes the events and removes album, favorite, rotation and hash rows | An instance drained between the response and the cleanup leaves orphaned rows and never publishes | wrong data | #2970 (unnamed) | Shutdown waits for `deps.Background()`; today nothing waits on it |

## State that spans requests

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| S1 | `internal/files/upload.go` (`SessionStore`); `sql/queries/upload_sessions.sql` | Resumable upload sessions and group reservations. Fixed in #2967: metadata and committed offsets live in `upload_sessions` and `upload_group_reservations`, chunks update offsets under `FOR UPDATE` row locks, and internal-drive `.part` files stage under `<filesDir>/.quark-uploads/` by relative name (hidden via `storageutil.IsInternalName`) | Any instance accepts chunks and completes a session opened on another, and an instance stop leaves live sessions intact | safe | #2967 | None needed |
| S2 | `internal/files/upload.go` (`admitDB`); `sql/queries/upload_sessions.sql` | Per-user (32) and overall (256) session caps. Fixed in #2967: admission expires overdue sessions and checks both counts in one PostgreSQL transaction under an advisory lock | Both caps hold across all instances | safe | #2967 | None needed |
| S3 | `pkg/util/downloadutil/token_store.go`; `sql/queries/download_tokens.sql` | Download tokens. Fixed in #2967: SHA-256 token digests live in `download_tokens` (never raw tokens), preserving the 60 s unused TTL, 10 m idle window once started, `in_flight` guard, and immediate revocation on path/serial mismatch | Any instance honors, resumes and releases a token issued by another | safe | #2967 | None needed |
| S4 | `pkg/util/vaultutil/vaultutil.go`; `lib/controllers/vault_controller.dart` | Vault unlock state. Fixed in #3456: the Quark holds none. `VaultSession` is gone; the app opens the account's vault key and keeps it in memory, and a password change re-wraps that one key rather than re-keying the items | Every instance serves the same wrapped key and ciphertext rows, and locking or unlocking is the app's own state | safe | #3456 | None needed |
| S5 | `pkg/util/sidecarutil/sidecarutil.go` (`Manager.Lock`); `internal/versions/store.go` | File version history locking. Fixed in #2967: `sidecarutil.Manager.Lock` layers a schema-scoped PostgreSQL session advisory lock on a pinned connection behind its 64 striped mutexes when a database is configured | Concurrent snapshots or restores on different instances serialize per store path and never delete each other's snapshot as a stray | safe | #2967 | None needed |
| S6 | `pkg/util/fileversionutil/fileversionutil.go:97-100` | `pending`: folders a file was trashed from since startup, swept on a local `trash_changed` | Delete on A, empty trash on B: no sweep, orphaned `.quark-versions` stores stay on disk. Already true across a restart | wasted work | #2965 (unnamed) | Relay, or a periodic sweep under a lock |
| S7 | `pkg/util/ratelimitutil/ratelimitutil.go:27-32`; `internal/server/deps.go` | Two `Limiter`s: a per-IP token bucket for auth, per-account for chat. The vault unlock limiter is gone with #3456: a wrong vault password fails in the app and sends nothing, so there is no unlock route left to bound | Each limit is N times looser | security | #2967 | Shared counters for auth. The vault half is resolved by #3456 |
| S8 | `pkg/util/ratelimitutil/ratelimitutil.go` (`LoginGuard`); `sql/queries/login_guard.sql` | `LoginGuard`: failure counts, exponential lockouts, and 30-day known sign-in addresses. Fixed in #2967: stored in `login_guard_records` and `login_guard_known` keyed solely on SHA-256 digests of normalized username, IP and pair (never plaintext PII), with in-memory fallback when no database is passed | Thresholds, lockouts and known-address exemptions hold identically across every instance and survive restarts | safe | #2967 | None needed |
| S9 | `pkg/util/settingsutil/settingsutil.go` (`Load`, `Bind`); `sql/queries/settings.sql` | The Quark's settings. Fixed in #3083: one row per setting in the `settings` table, read by a query on every use with no cache, and each setter writes its own row. `settings.json` is imported on the first start and set aside | Every instance reads the same rows, and a change to one setting cannot revert another | safe | #3083 | None needed |
| S10 | `pkg/util/settingsutil/settingsutil.go` (`AuthSaltSecret`) | The 32 random bytes keying the deterministic salt for unknown usernames. Fixed in #3083: an instance that finds none offers its own with insert-or-ignore and reads back what the database kept | Two instances on a fresh install end up with the same secret | safe | #3083 | None needed |
| S11 | `pkg/util/requestlogutil/requestlogutil.go` | The account-request history. Fixed in #3083: an insert into `account_request_history` and a trim to the newest `MaxEntries`, with no process-local lock and no temp file | Two admins deciding on different instances both land | safe | #3083 | None needed |
| S12 | `pkg/util/usersettingsutil/usersettingsutil.go` | Per-account settings. Fixed in #3083: one row per account in `user_settings`, removed with the account by its foreign key | Any instance reads and writes the same row | safe | #3083 | None needed |
| S13 | `internal/db/migrations/037_per_account_vault.up.sql` | The vault's database. Fixed in #3456: there is no `vaultDB` handle and no vault location; `vault_keys` and `vault_items` are ordinary tables in the main database | Every instance reads the same rows | safe | #3456 | None needed |
| S14 | `pkg/util/iosemutil/iosemutil.go:74-93`; `pkg/util/downloadutil/downloadutil.go:145` | IO semaphores and zip slots sized from `runtime.NumCPU()`; the copy class is 2 because of the one disk | CPU classes are right per host. The copy class, bound by the shared disk, becomes 2N | safe | none needed | Keep per instance; note it in [capacity](capacity.md) |
| S15 | `pkg/util/healthutil/healthutil.go:39-52` | `Collector`: a 5 s sample of this host, and the "CPU high since" marker | `/health` reports whichever host answered; the hostname and numbers alternate per poll | wrong data | #2970 (unnamed) | Label with the instance id |
| S16 | `internal/auth/display_signin.go` (`displaySignIns`); `sql/queries/auth_pending_codes.sql` | Screens waiting for a phone to sign them in or unlock them (#3435, #4722). Fixed in #2967: SHA-256 hashes of codes and poll tokens live in `auth_pending_codes` (`kind = 'display'`), capped at 64 in PostgreSQL | A screen started on A can be approved on B and claimed on either instance | safe | #2967 | None needed |
| S17 | `internal/auth/connect_code.go` (`connectCodes`); `sql/queries/auth_pending_codes.sql` | Connect codes a signed-in browser shows a phone (#2345). Fixed in #2967: SHA-256 hashes live in `auth_pending_codes` (`kind = 'connect'`), capped at 64 and atomically redeemed once in PostgreSQL | A code issued on A redeems once on B | safe | #2967 | None needed |
| S18 | `pkg/vfs/internal/hostfs/replace.go` (`replaceLocks`) | 64 striped mutexes on host paths, held for the hash check and rename of a write with `vfs.WriteOptions.IfMatch` (#5388) and for every other rename or remove of a file in a device namespace | Two saves with one `baseSha256` on different instances serialize for `.qslide`, `.qsheet` and `.qdoc` on the internal device, through S5's advisory lock. For any other file, a write on B can land between A's check and its rename, a window of one hash | wrong data | #5388 | An advisory lock per path, if plain files are edited across instances |

Confirmed safe: sessions. Tokens are random, only their SHA-256 is stored, and every request validates against
the `sessions` table (`pkg/util/authutil/authutil.go:1001-1012`, `internal/server/middleware/middleware.go:262-272`).
There is no in-memory session cache, signing key or CSRF secret. Connected-device tracking is a database upsert
(`middleware.go:143-163`). Albums, favorites, groups, calendar and chat rows are database-only.

## Local disk

Every path hangs off `storageutil.GetDataDir()` (D10). Each row says what a multi-instance install must do with
the path: put it on the share, or keep it on the instance.

| ID | Where | Path and writer | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| F1 | `internal/server/server.go` (`clearDataTmp`, `reapStaleFileTemps`); `pkg/util/storageutil/tmp_dir.go` (`InstanceID`, `InstanceTmpDir`, `ClearTmpDir`) | Fixed in #2968: per-process scratch lives under `<data dir>/tmp/<instance id>/` (`QUARK_INSTANCE_ID` or a random per-process id, `storageutil.InstanceID`). Shutdown removes only this instance's subtree; startup and the periodic maintenance loop reap sibling `tmp/<other>/` and legacy top-level entries only once every file inside is older than 24 h | Starting or stopping one instance leaves every other instance's live uploads and transcodes intact, and crashed peers' leftovers are reaped after 24 h | safe | #2968 | None needed |
| F2 | `internal/videos/transcode.go` (`prepareStaging`) | Fixed in #2968: transcode staging lives under `<data dir>/tmp/<instance id>/transcode-jobs`. Reaping files older than `processStart` touches only this instance's own directory | Another instance's live transcode output is in its own `tmp/<other>/` subtree and is never deleted | safe | #2968 | None needed |
| F3 | `pkg/util/storageutil/durable.go` (`WriteFileAtomic`, `commitExclusive`); `pkg/util/storageutil/reap.go` (`ReapStaleWriteTemps`); `internal/server/server.go` (`reapStaleFileTemps`) | Fixed in #2968: every file-replacing write goes through a `.vfs-write-*` temp beside the target, fsync, rename (or hard link / `O_EXCL` fallback for exclusive creates), and dir fsync. A periodic `maintenance_runs` task (`stale-write-temp-reap`, hourly) reaps orphaned `.vfs-write-*` files/dirs and `.quark-probe-*` files older than 24 h once per interval across the cluster | Readers never see a partial file, and crashed temp files are reaped automatically across all mounted roots | safe | #2968 | Confirm rename and `O_EXCL` semantics on the target network share |
| F4 | `pkg/vfs/helpers.go` (`hostMove`, `moveAcrossDevices`) | Fixed in #2968: `hostMove` detects cross-device renames with `errors.Is(err, syscall.EXDEV)`, and `moveAcrossDevices` writes through `hostfs.Write` (temp + fsync + rename) and removes the source only after atomic commit succeeds | Another instance never reads a half-written destination during a cross-device move | safe | #2968 | None needed |
| F5 | `pkg/vfs/helpers.go:424-484`, `:745-806` | Trash: directories and `.meta.json` sidecars, names carry 64 random bits | Naming is collision-safe. Restore is check-then-rename, a race the code already documents | safe | #2968 | Keep on the share |
| F6 | `internal/photos/thumbnails.go` (`CacheDir`, `writeCache`) | `<data dir>/cache/thumbnails`, deterministic key, unique `.vfs-write-*` temp, fsync, rename | Safe to keep per-instance (derived cache, rebuilt on demand) or share to avoid duplicate generation | safe | #2968 | Instance-local derived cache (sharing optional) |
| F7 | `internal/photos/thumbnails.go` (`ClientThumbnailsDir`, `StoreClientThumbnail`, `StoreClientPreview`, `FromClientThumbnail`, `FromClientPreview`) | Fixed in #2968: client-rendered thumbnails and previews (HEIC, video, 3D models, PDFs) are stored durably in `<files dir>/.quark-client-thumbnails` (registered in `IsInternalName` and `IsBackedUpInternalName`) with transparent read fallback to legacy `<data dir>/cache/thumbnails` | A thumbnail or preview uploaded through instance A is immediately served by instance B, and existing single-instance installs keep legacy thumbnails across upgrades | safe | #2968 | None needed |
| F8 | `pkg/util/avatarutil/avatarutil.go`; `pkg/util/avatarutil/helpers.go` | Fixed in #2968: user avatars are stored durably in `<files dir>/.quark-avatars/<user id>.jpg` or `.png` (registered in `IsInternalName` and `IsBackedUpInternalName`) with transparent read fallback to legacy `<data dir>/avatars` and legacy cleanup on overwrite or delete | A profile picture uploaded through instance A is immediately readable from instance B, and existing installs keep legacy avatars across upgrades | safe | #2968 | None needed |
| F9 | `pkg/backup/last_snapshot.go` | When the last snapshot backup completed. Fixed in #3083: the `lastSnapshotBackup` row of the `settings` table | Every instance reports the same time | safe | #3083 | None needed |
| F10 | `pkg/util/storageutil/disk_probe.go` (`ProbeDisk`, `writeProbeFile`) | Fixed in #2968: uses `os.CreateTemp(dir, ".quark-probe-*")` and registers `.quark-probe-` in `storageutil.IsInternalName` | Concurrent probes across instances never collide and never appear in user listings | safe | #2968 | None needed |
| F11 | `internal/files/office.go` (`stageSibling`) | Fixed in #2968: office conversions (.qsheet, .qdoc) stage under a unique `.vfs-write-convert-<rand><ext>` name, hidden by `IsInternalName` and covered by the F3 stale temp reaper | Concurrent conversions of the same file never collide, and crash leftovers are reaped after 24 h | safe | #2968 | None needed |
| F12 | `pkg/backup/table_backup.go` (`tableBackup.export`) | `vault_items_backup.db`, which replaced `vault_backup.db` in #3460. Fixed in #3084: built under a temp name of its own and renamed into place, as `chat_backup.db` is | Two exports never write one file, and a failed one leaves the previous backup whole | safe | #3084 | None needed |
| F13 | `pkg/backup/chat_export.go` (`ExportChat`) | `chat_backup.db`. Fixed in #3084: the temp name is unique to each export | Two exports no longer share a temp | safe | #3084 | None needed |
| F14 | `internal/server/server.go` (`ValidateStartOptions`, `certificateGetter`); `pkg/util/tlsutil/tlsutil.go` | `<data dir>/certs/server.crt` and `.key`. Fixed in #3086/#2969: `--multi-instance` / `QUARK_MULTI_INSTANCE=true` serves plain HTTP (TLS terminated at the load balancer), rejects `--tls-cert`/`--tls-key`, disables certificate refresh on hostname changes, and never creates `<data dir>/certs/` | None in multi-instance mode: TLS terminates at the load balancer and no instance writes a certificate pair | safe | #3086, #2969 | None needed |
| F15 | `internal/db/migrations/038_drop_household_vault.up.sql` | `<device data dir>/vault.db`. Fixed in #3456: the external vault file and `internal/db/vault_schema.go` are gone, and the vault is in the migration set | A PostgreSQL main database holds the vault like any other table | safe | #3456 | None needed |
| F16 | `pkg/util/storageutil/detector_linux.go` (`NewSingleRootDetector`); `internal/storage/handlers_devices.go` | `<data dir>/mounts/<serial>/` mount points. Fixed in #2969: multi-instance mode skips USB hotplug monitoring and auto-mounting, uses `NewSingleRootDetector()` to expose only the configured shared files root, and refuses USB mount/unmount routes with 409 | None in multi-instance mode: no instance creates or probes per-host mount points | safe | #2969 | None needed |
| F17 | removed (was `internal/install/install.go:77-118`); now `users.users.quark` in `nix/modules/appliance.nix` | `useradd --system quark` with no fixed uid. Overtaken by #4683: `quark install` is gone, and the appliance declares a system user with no fixed uid either | Two hosts give `quark` different user ids, so files one writes to the share can be unreadable by the other. Containers built from one image do not have this | failed request | #2968 (unnamed) | Pin the uid and gid |

Host temp (`$TMPDIR`) is used for RAW conversion (`internal/photos/decode.go`) and for
update downloads, with unique names and request scope. It stays per instance. There is no `flock`, POSIX record lock
or lock file anywhere in the backend; the only `O_EXCL` is the fallback in F3.

### Path disposition (shared mount vs. instance-local)

In a multi-instance install with PostgreSQL, **no SQLite database file is opened on the shared mount** (D5). Every
on-disk path falls into one of two dispositions:

| Path | Disposition | Durability & rebuild behavior |
| --- | --- | --- |
| `<files dir>/` (user files, `.quark-originals/`, `.quark-versions/`) | **Shared mount** | Durable user content and sidecars. All replacing writes commit via `.vfs-write-*` + fsync + rename (F3, F4). |
| `<files dir>/.quark-emoji/` | **Shared mount** | The household's chat emoji (#5366), one `<name>.png` each. Hidden by `IsInternalName`, backed up (`IsBackedUpInternalName`). An add never overwrites, on any instance; adds racing on two instances can pass the 200 cap by one. |
| `<files dir>/.quark-avatars/` | **Shared mount** | Durable user profile pictures (F8). Hidden by `IsInternalName`, backed up (`IsBackedUpInternalName`), with transparent read fallback to legacy `<data dir>/avatars/`. |
| `<files dir>/.quark-client-thumbnails/` | **Shared mount** | Durable client-rendered thumbnails and previews for HEIC, video, 3D models, and PDFs (F7). Hidden by `IsInternalName`, backed up (`IsBackedUpInternalName`), with transparent read fallback to legacy `<data dir>/cache/thumbnails/`. |
| `<data dir>/trash/` (sibling of `<files dir>`) | **Shared mount** | Durable trashed files and `.meta.json` sidecars with 64-bit random names (F5). |
| `<data dir>/tmp/<instance id>/` (`upload-sessions/`, `transcode-jobs/`) | **Instance-local (or instance-scoped on share)** | Ephemeral per-process scratch (F1, F2). Safe to lose on crash; each instance cleans only its own `<instance id>/`, and stale sibling subtrees (>24 h untouched) are reaped automatically. |
| `<data dir>/cache/thumbnails/` | **Instance-local** | Derived server-generated thumbnail tiers (F6). Safe to lose and regenerate on demand per instance (can optionally be shared to reduce regeneration). |
| `<data dir>/chat-attachments/` | **Shared mount** | The ciphertext of every file sent in chat, one folder per channel, named by database rows. Durable; an orphan sweep removes files no row names. |
| `<data dir>/server-identity.pem` | **Shared mount** | The server identity key clients pin (#3217). Made once; every instance has to answer a challenge with the same key. |
| `<data dir>/restic.key`, `<data dir>/secrets/offsite-creds.key` | **Shared mount** | The backup repository password and the machine key sealing the off-site bucket's access keys (#4448). Whichever instance claims a backup job needs both. Losing them loses access to the backups. |
| `<data dir>/gdrive-tokens/` | **Shared mount** | One OAuth refresh token file per Google Drive import job. Whichever instance claims the job needs it. |
| `<data dir>/cache/comics/`, `<data dir>/cache/lyrics-lookup/` | **Instance-local** | Extracted comic pages and looked-up lyrics. Derived; safe to lose and rebuild on demand per instance. |
| `<data dir>/maps/tiles/`, `<data dir>/lensfun/`, `<data dir>/dictionaries/` | **Instance-local** | Offline map packs, lensfun XML profiles, and `.qdict` book dictionary packs fetched from upstream catalogs; safe to delete and download again. A pack fetched through one instance is missing on the others, so [`docs/design/instance-id.md`](../design/instance-id.md) asks whether these should be shared. |
| `<data dir>/certs/`, `<data dir>/mounts/`, `/var/lib/quark/tsnet`, `$TMPDIR` | **Instance-local** | Host-bound TLS certs (terminated at the load balancer in multi-instance mode, F14), local USB mount points (F16), tailnet state (M2), and request-scoped OS temps. |

### Notes for future object storage

Object storage (S3 / Azure Blob / GCS) is not required for #2968, but the shared-mount audit surfaces what would
stand in its way later:

1. **Direct host-path callers (`vfs.HostPath` / `os.Open`)**: video keyframe extraction (`internal/videos`), RAW
   conversion (`internal/photos`), avatars (`pkg/util/avatarutil`), client thumbnails (`internal/photos/thumbnails.go`),
   chat attachments (`internal/chat/attachments.go`), and restic backups (`pkg/backup`) currently open host paths
   directly rather than streaming through `vfs.VFS`. Moving to object storage requires routing those through `vfs.VFS`
   (or a small object-backed blob interface) and spooling to local `$TMPDIR` only when a native decoder needs seekable
   local files.
2. **POSIX rename and hard-link assumptions**: `pkg/vfs` relies on atomic `os.Rename` for moves, folder renames,
   trash/restore, and `.vfs-write-*` commits, and `os.Link` for `IfNoneMatch: "*"` exclusive creates. Object stores
   provide conditional `PutObject` (`If-None-Match: *`) for atomic creates and overwrites, but lack O(1) directory
   rename — folder renames and trash/restore would need metadata-backed logical paths or prefix copy-and-delete.
3. **Random-access streaming (`io.ReadSeeker` / `io.ReaderAt`)**: ZIP/OOXML readers (`internal/files/office.go`),
   EPUB/CBZ readers, MP4/MKV metadata probes (`internal/videos`, `internal/playback`), and HTTP Range requests expect
   efficient random seeks, which on object storage require HTTP Range-backed readers with small read-ahead buffering.
4. **File version history (`S5`) and resumable upload sessions (`S1`)**: both currently assume local directory scans
   and same-filesystem rename from staging; object storage maps naturally to multipart uploads (`S1`) and versioned
   object keys indexed in PostgreSQL (`S5`).

## One machine

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | `internal/settings/remote.go`; `internal/server/server.go`; `internal/settings/handlers.go` | Embedded `tsnet` was replaced by `tailscaled` LocalAPI. Fixed in #2969: multi-instance mode does not start remote access at boot, reports `available: false` (`reason: "multi_instance"`) on status and diagnostics, and refuses enable, disable, pair, and paths routes with 409 | None in multi-instance mode: remote traffic enters through the load balancer | safe | #2969 | None needed |
| M2 | `internal/settings/remote.go`; `internal/settings/localapi.go` | `<data dir>/tsnet/` was retired when embedded `tsnet` moved to `tailscaled` LocalAPI. Fixed in #2969: multi-instance mode never dials `tailscaled` or touches `<data dir>/tsnet/` | None in multi-instance mode: no instance creates or shares a node identity | safe | #2969 | None needed |
| M3 | `internal/settings/provision.go`; `internal/settings/handlers.go` | `DeviceID()` and `Enroll`. Fixed in #2969: multi-instance mode skips boot-time enrollment and refuses `POST /settings/remote-access` and `POST /settings/remote-access/devices` with 409 | None in multi-instance mode: provisioning is never called | safe | #2969 | None needed |
| M4 | `internal/system/version.go` | In-app self-update binary replacement was retired in favor of NixOS and container images. Fixed in #2969: `GET /version` exposes `multiInstance: true` and `updatesDisabled: true` so Settings explains updates arrive through the container image | None in multi-instance mode: the container image is the version | safe | #2969 | None needed |
| M5 | `cmd/quark/serve/serve.go`; `internal/system/version.go` | `RunInstalledUpdate` and `QUARK_UPDATE_DIR` were retired with the in-app updater; multi-instance mode also skips `AutoMigrateSQLiteToPostgres` and reports `updatesDisabled: true` on `GET /version` | None in multi-instance mode: replicas never self-exec an update binary or touch legacy SQLite files | safe | #2969 | None needed |
| M6 | `internal/server/server.go` (`setupServices`) | `watchUsbDevices` hotplug monitor. Fixed in #2969: not started in multi-instance mode, and `OnDevicesChanged` hardware listeners are skipped | None in multi-instance mode: no instance probes or auto-mounts USB hardware | safe | #2969 | None needed |
| M7 | `internal/server/server.go` | `vaultDeviceMonitor`. Fixed in #3456: removed, with the `vault_device_*` and `vault_storage_changed` events, since the vault no longer lives on a drive | Nothing to disagree about | safe | #3456 | None needed |
| M8 | `internal/server/deps.go`; `pkg/util/storageutil/detector_linux.go`; `internal/storage/handlers_devices.go`; `internal/camera/routes.go` | `StorageService` and `VFSRegistry`. Fixed in #2969: multi-instance mode uses `NewSingleRootDetector()` (no `udisks2`/USB probing), registers only the primary `files` namespace, exposes `multiInstance: true` on `GET /storage/devices/status`, and refuses USB mount/unmount, role changes, and camera-card routes with 409 | Every instance exposes the same configured shared files root and no per-host hardware drives | safe | #2969 | None needed |
| M9 | `internal/system/ssh.go`; `internal/system/hostname.go`; `internal/admin/restart.go` | Host-level controls (`SSHSystem`, `HostnameSystem`, host restart; `repairSystem` was already retired). Fixed in #2969: multi-instance mode reports `available: false` (`reason: "multi_instance"`) on GET/status and refuses mutations with 409 | None in multi-instance mode: no replica mutates host SSH, hostname, or restarts an individual host behind the balancer | safe | #2969 | None needed |
| M10 | `nix/modules/appliance.nix`; `internal/system/hostname.go` (`MultiInstanceHostnameSystem`) | Avahi `_quark._tcp` advertisement was moved into the NixOS appliance module (`services.avahi`); container images do not advertise mDNS, and `MultiInstanceHostnameSystem` leaves `AdvertisedHostname` nil so Avahi D-Bus is never queried | None in multi-instance mode: instances do not advertise individual LAN addresses behind the load balancer | safe | #2969 | None needed |
| M11 | `nix/modules/appliance.nix` (was `internal/install/system_service.go:60-78`, removed in #4683); `pkg/util/memutil/memutil.go` | One fixed unit name, ports 80 and 443, `GOMEMLIMIT` at 60% of host RAM | Two instances on one host overwrite the unit, fail to bind, and together claim 120% of RAM | failed request | none needed | One instance per host or container; documented in `docs/container.md` |

## Shutdown and rolling upgrades

| ID | Where | What it holds or does | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| U1 | `internal/server/server.go:537-552` | On SIGTERM: stop the sync worker, jobs and tailnet, close upload sessions, wipe tmp, `os.Exit(0)`. There is no `http.Server.Shutdown` in the tree | In-flight requests, downloads and sockets are cut with no drain and no close frame; `deps.Background()` is never waited on | failed request | #2970 | Flip readiness, drain with a deadline, close sockets with a reconnect code |
| U2 | `internal/server/routes.go:115-123` | `NoRoute` answers every unmatched path, `/api/` included, with `200 text/html` | A new frontend calling a new endpoint on an old backend gets HTML: reads fail to parse, and a write "succeeds" having done nothing. The client already works around this once (`lib/services/auth_service.dart:738-756`) | wrong data | #2970 (unnamed) | JSON 404 under `/api/` |
| U3 | `internal/server/routes.go:44-45`, `:107`; `web/index.html:297` | The web build is embedded per binary, entry file names carry no content hash, and no `Cache-Control` or `ETag` is set | `index.html` from build N and `main.dart.js` from N+1: a blank page during the rollout window | failed request | #2970 | Version-prefixed asset paths, or one shared copy; `no-cache` on the entry files |
| U4 | `lib/services/files_service.dart:1166`; `lib/pages/settings_page.dart:467` | The client never compares its build with the server's; `/version` only feeds a label | Nothing tells a tab loaded from build N to reload once the fleet is on N+1 | wrong data | #2970 | Stamp responses with the build; prompt a reload on mismatch |
| U5 | `lib/services/auth_service.dart:739-766`; `lib/services/auth_secret.dart:34-36` | The client probes `GET /auth/salt` to learn which credential shape the Quark takes, then posts | Probe on N+1, post on N: a sign-in rejected on one attempt and accepted on the next | failed request | #2970 (unnamed) | The N and N+1 compatibility rule has to cover auth |

## The client

| ID | Where | What it assumes | With two instances | Bad | Issue | Direction |
| --- | --- | --- | --- | --- | --- | --- |
| C1 | `lib/services/events_service.dart:121`, `:225-226`; `lib/utils/events_config.dart` | Events missed while disconnected are gone, so a reconnect means reload. Backoff 1 s to 30 s with jitter | Files, Photos, Trash, chat messages and account state reload on reconnect and are fine on a different instance | safe | none needed | Keep |
| C2 | `lib/controllers/jobs_controller.dart:123`; `lib/controllers/notifications_controller.dart:242`; `lib/controllers/chat_controller.dart:179`; `lib/controllers/hostname_controller.dart:37`; `lib/services/content_search_service.dart:69` | These listen to `events` only, never to `reconnects` | They stay stale after a reconnect, which a rollout forces on every client | wrong data | uncovered | Deliver a synthetic `resync` on reconnect; most of them already handle that kind |
| C3 | `lib/utils/auto_refresh_mixin.dart:116` | Pages with the mixin refetch every 15 s by default; the user can turn it off | Bounds E1's staleness on those pages. It does not cover the jobs badge, notifications, feature flags or a hostname change | wrong data | #2965 | Not a fix; fix E1 |
| C4 | `lib/widgets/system/storage_tab.dart` (`_pollStatus`) | The 2 s backup status poll. Fixed in #3084: the status comes out of the job row (J12), and a 404 ends the poll | Any instance answers. A transient error on one instance is retried on the next tick | safe | #3084 | None needed |
| C5 | `lib/services/authenticated_service.dart:131-133` | Any 401 means the token is dead everywhere, so the client signs out | Safe while every instance reads the same `sessions` table and outages answer 503 | safe | #2955 (trap) | Read-your-writes for sessions; no 401 for a local reason |
| C6 | `lib/controllers/vault_controller.dart` | "Unlocked". Fixed in #3456: it is the key the app opened, not state on the Quark | Any instance serves the ciphertext an unlocked app reads, so the unlock form never reappears on a refresh | safe | #3456 | None needed |

## Uncovered: proposed new sub-issues

These rows have no home in #2965 through #2971. Grouped into the issues they would make:

1. **An instance id, and a root split into shared and instance-local** (D10). A prerequisite for F1, F2, J1 and
   M2, and for deciding every "if the data dir is shared" row. #3088. The instance id is done; the root
   split is designed in [`docs/design/instance-id.md`](../design/instance-id.md) and not built.
2. **Settings and small files move to the database** (S9, S10, S11, S12, F9): #3083. Done: `settings.json`, the
   auth salt secret, the account-request history, per-user settings and the last-snapshot marker are rows.
3. **Backup jobs on the job queue** (J12, F12, F13, C4): #3084.
4. **Factory reset with more than one instance** (D4, D9): #3085.
5. **TLS in multi-instance mode** (F14): #3086. Done with #2969: `--multi-instance` / `QUARK_MULTI_INSTANCE=true` serves plain HTTP for load-balancer TLS termination, rejects `--tls-cert`/`--tls-key`, and never creates `<data dir>/certs/`.
6. **Client resync on reconnect** (C2).

Rows marked "(unnamed)" should be added to the text of the issue named beside them. The ones that change an
issue's shape:

- **#2965**: the relay needs a wire envelope for `Audience` and job `UserID` (E3), and `Seq` must be restamped
  locally, never carried across (E2). Access and account changes are a security path, so "best effort" delivery
  is not enough for them (E4).
- **#2966**: cancel (J3), the wake channel (J4), and the boot-time backfills (J10, J11, D11) were missing, and
  shutdown should release jobs to `pending` (J6). Done for J1 to J4 and J6 to J9. The backfills (J10, J11, D11)
  are still open: skipping one on a lone device that restarts would leave files out of the
  index until its next boot.
- **#2967**: done for S1, S2, S3, S5, S8, S16, and S17 (upload sessions and caps, download tokens, version locks,
  login lockouts, display sign-in codes, and connect codes); S4 and C6 were already resolved by #3456. Only S7
  (shared per-IP token-bucket rate limiters) remains per-instance.
- **#2968**: Done for F1, F2, F3, F4, F7, F8, F10, and F11: per-process `tmp/<instance id>/` scoping with 24 h
  stale-sibling reaping (F1, F2), periodic `maintenance_runs` reaping of stale `.vfs-write-*` / `.quark-probe-*`
  temps (F3), atomic cross-device moves with `errors.Is(err, syscall.EXDEV)` (F4), durable shared-mount
  `.quark-avatars` and `.quark-client-thumbnails` with legacy read fallback (F7, F8), unique disk probe temps (F10),
  and unique `.vfs-write-convert-*` office conversion temps (F11). F17 (fixed uid/gid in non-container host installs)
  remains noted for the NixOS appliance.
- **#2969**: done (with #3086) for F14, F16, and M1–M6, M8–M10: `--multi-instance` / `QUARK_MULTI_INSTANCE=true` serves plain HTTP, skips legacy SQLite auto-migration, disables remote access, USB monitoring/probing/hardware routes, SSH, hostname, host restart, and Avahi queries, and exposes `multiInstance` on the API. The external vault location (S13, F15) was already removed in #3456.
- **#2970**: `NoRoute` returning HTML for API paths (U2), unknown job kinds (J5), the post-response cleanup
  goroutine (J13), and auth capability probing (U5).

## Guarding against new per-process state

A lint can catch the declaration and cannot judge it. `scripts/check-go-structure.bash` could fail a new
package-level `var` of type `sync.Mutex`, `sync.RWMutex`, `sync.Map`, `map[…]` or `atomic.*` outside an
allowlist, the way it already confines `os` calls. That would have flagged `settingsutil`, `requestlogutil`,
`remoteutil` and `transcodeutil.processStart`. It would not have flagged anything on `deputil.Dependencies`,
which is where most of this page lives and where AGENTS.md tells new state to go, and it cannot tell a CPU
semaphore (fine) from an upload session map (not).

So the practical guards are two. The harness from #2971 (`make test/multiinstance`, CI's `test-multiinstance`) is
the only check that proves behavior. This page is the
check at review time: a change that adds a member to `Dependencies`, a goroutine to `server.go`, or a path under
the data dir adds a row here saying which of the dispositions it takes. The lint is cheap enough to add as a prompt
to do that, and should not be mistaken for coverage.

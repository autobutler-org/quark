# Durability

What survives when the power dies or the device shuts down uncleanly, and why. The bar (#2517) is that software
never quietly corrupts the vault or an upload: a crash may lose work that was still in flight, but nothing
half-written is ever presented as complete, and nothing already acknowledged is lost.

Two failures look alike from outside and are not:

- **A process crash** (a panic, `kill -9`, the OOM killer). The kernel still holds every byte the process wrote,
  and writes it out later. Only the ordering of Quark's own steps matters.
- **A power cut.** Whatever the kernel had not yet written to disk is gone, and it does not go in the order it was
  written: a rename can reach the disk before the bytes of the file it names. Only data that was flushed
  (`fsync`) before the cut is guaranteed to be there.

## PostgreSQL

The main database is PostgreSQL ([The database](data.md#the-database)). A committed transaction is durable when
the server flushes its write-ahead log before it acknowledges the commit. A write that spans more than one
statement is one transaction, so a crash leaves all of it or none.

A schema migration is one transaction too, recorded in `quark_migrations` in the same commit, so a power cut
during one leaves the schema as it was and the next start runs it again. Quark does not start on a database it
cannot carry forward and does not empty it (#3127); [Data](data.md#main-schema) has the full list of what
startup does.

| Write                                  | Commit point                                                       |
| -------------------------------------- | ------------------------------------------------------------------ |
| Vault setup                            | one `INSERT` of the account's wrapped vault key                    |
| Vault item create, edit, delete        | one statement each                                                 |
| Vault restore from a backup            | one transaction                                                    |

`db.ConnectToPostgres` checks the server before it migrates anything, and refuses to start, changing nothing,
on any of these:

| Setting              | Refused                         | Why                                                         |
| -------------------- | ------------------------------- | ----------------------------------------------------------- |
| `server_version_num` | below 140000 (PostgreSQL 14)    | the oldest version the PostgreSQL project still supports    |
| `fsync`              | `off`                           | a power cut or OS crash can corrupt the database            |
| `synchronous_commit` | `off`                           | a crash can lose a commit Quark already acknowledged        |

Every other `synchronous_commit` (`on`, `local`, `remote_write`, `remote_apply`) flushes the local WAL before the
commit returns and is accepted. Both settings are read as Quark's session sees them, so a per-role or
per-database `off` is refused as well. On a managed service `fsync` usually cannot be changed and is on;
`synchronous_commit` can be set per role, with `ALTER ROLE <user> SET synchronous_commit = on`.

What stays the operator's responsibility:

- the storage under the server, and that it honors a flush;
- `full_page_writes` left on;
- replication and failover settings, if any, and what a failover can lose;
- backups and point-in-time recovery of the database ([Backup](backup.md#the-database-dump));
- whatever a managed service does or does not promise beyond these.

`/health` pings the database on every request and reports `healthy: false` with an alert
when it does not answer within two seconds.

A snapshot backup writes the database as one custom-format `pg_dump`, `postgres_backup.dump`, beside the files
([Backup](backup.md)).

## Files

Every write that lands a user file goes through a temp file beside its destination and a rename:

1. Stream the bytes into a temp named with `storageutil.WriteTempPrefix` (listings hide it, #1828).
2. `fsync` the temp.
3. Rename it over the real name, or hard-link it when a taken name must be refused atomically.
4. `fsync` the directory, so the new name itself survives.

`storageutil.WriteFileAtomic` does all four and backs `LocalVFS.Write` and `StorageServiceVFS.Write`.
`vfs.moveFileIn` (resumable-upload commits, transcode output) flushes the staged file before renaming or linking
it, and the directory after; where it cannot rename or link — another filesystem, or exFAT, which has no hard
links — it copies through `Write` rather than into the real name. Every upload, to any device, lands through one
of the two (#2643): a device's files are a `StorageServiceVFS` namespace of their own.

The small state files Quark keeps beside the database go through the same helper, by way of
`storageutil.WriteFileAtomicPerm`, which keeps a private file private (#2611):

| File                                   | Written by                                                         |
| -------------------------------------- | ------------------------------------------------------------------ |
| A trashed item's `.meta.json` sidecar  | `StorageServiceVFS.Trash`; if it fails, the item goes back         |
| `certs/server.key`, `certs/server.crt` | `tlsutil`, key first: the cert decides whether to regenerate       |
| `secrets/chat-poll-voter.key`          | `chatutil`, once, and only if the name is free (#3942)             |
| `backup_manifest.json`                 | `backup.WriteManifest`                                             |

A power cut during one of those writes leaves the previous version whole, never an empty or partial file.

Three things that used to be files beside the database are rows in it now, so that every instance on one database
shares them (#3083) and the database's transaction is what makes a write whole: the Quark's settings (`settingsutil`, one
row of `settings` each), each account's own settings (`usersettingsutil.Save`, `user_settings`), and the account
request history (`requestlogutil.Append`, `account_request_history`). On start the server imports `settings.json`,
`user-settings/` and `account-request-history.jsonl` from the data directory of an older Quark and renames each
with an `.imported` suffix; a value already in the database wins. When the last snapshot backup completed is no
longer recorded apart from the backups: it is read from the run folders on the backup drives (#4044).

Resumable uploads stage under `<data dir>/tmp/upload-sessions`. A session interrupted by a crash is never
committed, so no partial file reaches the user's folders; `storageutil.ClearTmpDir` removes the staged bytes on
the next start, and the client starts the upload again.

## Residual risk

In plain English, for support copy:

- **An upload that was still in progress when the power went out is lost** and has to be started again. It never
  shows up as a broken file.
- **An upload finished in the last moment before the cut** is either there, whole, or not there at all.
- **A vault change still being saved** is either saved or not.
- Hidden `.vfs-write-*` temp files interrupted by a power cut stay on disk (hidden from listings) until
  something removes them. They cost space, not correctness.
- A drive or SD card that lies about flushing, or fails outright, is a hardware failure no software ordering can
  recover from.

## How it is tested

- Unit tests pin each ordering rule: `storageutil/durable_test.go`. The state files above each have a test that hard-links the old file before
  rewriting it, so a write that truncates in place shows up as the link changing:
  `storageutil/trash_durable_test.go`, `tlsutil/tlsutil_test.go`, `backup/manifest_test.go`.
- `make test/chaos/powercut` runs the real write paths on [LazyFS](https://github.com/dsrhaslab/lazyfs), a FUSE
  file system that loses everything not yet flushed when it is killed, cuts the power at chosen points mid-write,
  and checks what reached the disk. See [`test/chaos/powercut/README.md`](../../test/chaos/powercut/README.md).

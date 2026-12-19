# Moving an install from SQLite to PostgreSQL

Quark runs on PostgreSQL. A data directory from a build that ran on SQLite still holds `quark.db`, and its rows
are moved into PostgreSQL once: automatically when `quark serve` starts, or by hand with
`quark move-to-postgres`. Both copy every row of `quark.db` into an empty PostgreSQL database and check that each
table ends with the same row count and the same SHA-256 checksum it started with. The code is
`db.MoveToPostgres` in [`internal/db/move_postgres.go`](../../internal/db/move_postgres.go) and
`db.AutoMigrateSQLiteToPostgres` in [`internal/db/auto_migrate_postgres.go`](../../internal/db/auto_migrate_postgres.go);
the command is a thin wrapper around the first.

The SQLite file is opened read-only, so a failed move leaves it as it was. There is no move back: the server
does not run on SQLite.

## On start

Before it opens its database pool, `quark serve` calls `db.AutoMigrateSQLiteToPostgres`
([`cmd/quark/serve/serve.go`](../../cmd/quark/serve/serve.go)). It does nothing when the data directory has no
`quark.db`. Otherwise it fingerprints the file and looks in PostgreSQL's `settings` for a receipt of an earlier
move:

| What PostgreSQL holds                       | What startup does                                                                  |
| ------------------------------------------- | ---------------------------------------------------------------------------------- |
| No receipt                                  | Runs `db.MoveToPostgres`, which records the receipt in the same transaction        |
| A receipt with the same fingerprint         | Copies nothing; a power cut after the commit, or an earlier `quark move-to-postgres` |
| A receipt with a different fingerprint      | Refuses to start and changes nothing                                               |

Once the rows are in, it writes the receipt beside the file as `quark.db.migrated.json` and renames `quark.db`
(with any `-wal` and `-shm` sidecars) to `quark.db.pre-postgres.bak`, then logs one line naming both. In
multi-instance mode (`--multi-instance` or `QUARK_MULTI_INSTANCE=true`) the step is skipped, so replicas never
inspect a SQLite file on a shared volume.

## By hand

```bash
sudo systemctl stop quark
sudo -u quark quark move-to-postgres --database-url 'postgres://quark:secret@db.example:5432/quark'
```

- **Stop the service first.** The copy reads one consistent snapshot of the SQLite file, so a running server
  cannot corrupt it, but anything the server writes after the snapshot would not reach PostgreSQL.
- **Run it as the service user.** `--sqlite` defaults to `quark.db` in the data directory of whoever runs the
  command, which for the service account is the install's. Pass `--sqlite` to name a file elsewhere.
- **`--database-url`** defaults to `QUARK_DATABASE_URL`. The database must be empty, or one Quark has migrated
  but no account has been created in yet.

When it finishes it prints each table's row count and checksum, the total and the time taken, and which tables
were rebuilt, skipped or filled rather than copied. It records the receipt in PostgreSQL and leaves `quark.db`
in place. Then the next step: set `QUARK_DATABASE_URL` for the service with `sudo systemctl edit quark`, a
drop-in that survives the unit being rewritten by `quark install`, and start the service. Its first start finds
the matching receipt and archives `quark.db`.

## What it guarantees

- **The SQLite file is never modified.** It is opened with `mode=ro`, so the driver refuses every write, and a
  missing file is an error rather than a new empty database. A file in WAL mode is copied to a private
  temporary directory first, so transactions not yet checkpointed are read without touching the original.
- **Older SQLite schemas move as they are.** The copy takes the columns both sides have; a column added since
  gets its PostgreSQL default or `NULL`. A table the SQLite file does not have is skipped, keeping what the
  migrations seeded, unless `missingTableBackfills` says how the migration that created it fills it for
  existing accounts (`user_app_grants`, `calendar_link_keys`), in which case the move fills it the same way for
  the copied accounts.
- **A failed or interrupted run leaves nothing behind.** The whole copy into PostgreSQL is one transaction:
  emptying the tables, the copy, the identity sequences, the verification and the receipt. Any error, a count
  or checksum that does not match included, rolls it back.
- **Rerunning is safe.** After a failed run PostgreSQL is as it was, so the next run starts over. After a
  successful run the database has accounts in it, and the move refuses to run again rather than overwrite what
  the server has written since. It looks for accounts before it migrates anything, so a database in use that
  is behind this build's schema is refused as it is, not upgraded first.
- **The target is migrated first,** through the same code the server's startup uses, so it refuses a database
  Quark did not make, one marked dirty, or one with unsafe durability settings, with the same messages.

## How the rows move

Every PostgreSQL table the SQLite file also has, the rebuilt tables, and every table that references one of
them are emptied with `TRUNCATE ... RESTART IDENTITY`, which clears the rows the migrations seed (the install
id, the `everyone` group, the default calendar and chat channel) so that SQLite's own take their place. The
install keeps its install id.

Tables are copied in foreign-key order, read from `pg_constraint`, each one after every table it references. A
table that references itself, like `photo_albums.parent_id`, arrives in one `COPY` statement, and PostgreSQL
checks a non-deferrable foreign key at the end of the statement, so the order of its rows does not matter.

Each table is streamed with `COPY FROM STDIN`: one row is in memory at a time, and every value is converted to
its PostgreSQL column's type.

| PostgreSQL column  | What SQLite hands back                                 | Conversion                               |
| ------------------ | ------------------------------------------------------ | ---------------------------------------- |
| `TIMESTAMPTZ`      | a `time.Time`, or text from before `_time_format`      | to UTC; text in SQLite's datetime form or RFC 3339 is parsed, anything else stops the move naming the value |
| `BOOLEAN`          | the integer 0 or 1                                     | `false` / `true`                         |
| `BIGINT`           | an integer, including a 0/1 flag and an autoincrement id | as it is, ids included                  |
| `DOUBLE PRECISION` | a float, or an integer SQLite stored in a `REAL`       | to a float                               |
| `BYTEA`            | a blob, or text stored in a `BLOB` column              | the bytes; an empty blob stays empty, not `NULL` |
| `TEXT`             | text, or a number stored in a `TEXT` column            | as text                                  |

A `NULL` stays `NULL`, and a value of any other type stops the move with the table and column named. Ids are
copied as they are, and each identity sequence is then moved past the highest id copied, so the next insert
gets a new one.

After each table the row count and a SHA-256 checksum over its rows, in a canonical encoding that does not
depend on row order, are compared between the SQLite snapshot and PostgreSQL.

## Derived data

- **Content search** (`file_content`) is left empty, not copied. It is the text extracted from every
  document, and the server's startup backfill extracts it again from the files on every device, so the first
  start on PostgreSQL rebuilds it, and its generated `search_vector` with it. SQLite's FTS5 index over it,
  `file_content_fts`, is not in the PostgreSQL schema at all.
- **Filename search** (`file_index`) is left empty, not copied. `indexutil.FileIndex.BuildAndWatch` walks every
  device when the server starts and writes it again. SQLite's trigram index over it,
  `file_index_fts`, is not in the PostgreSQL schema.
- **Music search**'s FTS5 index, `music_tracks_fts`, is not in the PostgreSQL schema either. The library itself,
  `music_tracks`, is copied.
- **Every PostgreSQL index** is built by PostgreSQL as the rows arrive; none is copied.

## Downtime

The service is stopped for the whole copy, so the downtime is the command's run time plus a restart.

Measured on a SQLite file shaped like a home library, 54 MB: 4 accounts with a vault key each, 100,000
`photo_hashes` rows, 100,000 `vfs_metadata` rows, 5,000 chat messages and 400 vault items, plus the rows the
migrations seed. The command printed `Moved 205415 rows in 36 tables in 3.336s`, on an AMD Ryzen 7 2700X
(16 threads, 15 GiB) with PostgreSQL 18.6 on the same machine and both the SQLite file and PostgreSQL's data
directory on tmpfs. That is close to the best case: a device on eMMC or an SD card, or a PostgreSQL across a
network, takes longer, and the command's own figure is the one to trust for a given install.

The time grows with the number of rows rather than with the size of the files, which
stay on disk: the tables are accounts, sessions, albums, photo hashes, vault and chat rows, jobs and VFS
metadata. `file_content`, the extracted text of every document and the largest table on an install with many
documents, is not copied, so it costs the move nothing; its rebuild runs in the background after the server
is back.

## Not covered

- **The admin page.** A move is started by `quark serve` or the command; there is no admin page for it.
- **PostgreSQL to SQLite.** The server does not run on SQLite, so there is nothing to move back to.

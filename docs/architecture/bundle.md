# Moving a whole Quark to a new install

A bundle is one tar file holding an install's database rows and its files: what a new install needs to be that
Quark (#3838). `quark bundle export` takes it on the source, and `quark bundle import` starts a new, uninitialized
install from it.

The code is `bundleutil.Export` and `bundleutil.Import` in
[`pkg/util/bundleutil`](../../pkg/util/bundleutil/bundleutil.go), over `db.ExportDatabase` and
`db.ImportDatabase` in [`internal/db/bundle.go`](../../internal/db/bundle.go). The command is a thin wrapper
around them.

## What a bundle holds

| Entry           | What it is                                                                                  |
| --------------- | ------------------------------------------------------------------------------------------- |
| `postgres.dump` | every row of the database, as a custom-format `pg_dump`. Always the first entry              |
| `files/`        | the internal drive's files, the version store included                                        |
| `trash/`        | the internal drive's trash                                                                    |
| `avatars/`      | profile pictures                                                                              |

Accounts, sessions, groups, albums, access grants, the vault, the chat and the install id are all rows in the
dump. A bundle written by a build that ran on SQLite holds `quark.db` in its place; import still reads it, through
`db.MoveToPostgres` ([Moving to PostgreSQL](postgres-move.md)).

Nothing else in the data directory is carried: `cache/` and `tmp/` are rebuilt or staging, `certs/` and
`mounts/` belong to the machine, `secrets/` holds the poll voter key, which stays off every copy of the data so
the new install's anonymous polls keep their answers but not whose they are (#3942), and the files an older Quark kept its settings in are rows in the database
now. A USB drive's files are on the drive, which moves with it.

## Taking a bundle

```bash
sudo systemctl stop quark
sudo -u quark quark bundle export -o /tmp/quark-bundle.tar --database-url "$URL"
```

- **It only reads the source.** `pg_dump` reads the database and changes nothing. It needs the PostgreSQL client
  tools (`pg_dump`, `pg_restore`) on `PATH`.
- **Stop the service first** so the rows and the files agree. A running server cannot corrupt the bundle, but
  what it writes after the dump would be missing from it, and a file uploaded meanwhile may have no row.
- **Run it as the service user,** so `--data-dir` defaults to the install's data directory.
- **`--database-url`** names the PostgreSQL database the install runs on. Without it the command reads
  `QUARK_DATABASE_URL` as the server does.
- **The source must be at this build's schema.** If it is older, start this build on it once so it migrates,
  stop it again, and rerun. The export will not migrate it, because that would change it.
- **`-o`** must name a file that does not exist yet. A failed export removes what it wrote.

## Starting a new install from it

```bash
sudo systemctl stop quark
sudo -u quark quark bundle import /tmp/quark-bundle.tar --database-url "$URL"
```

The target is a new install: its database is empty, or migrated with no account yet. One that has an account is
refused before anything is written, files included, and nothing on it changes. There is no merge.

1. The files are written into the data directory, each through an `os.Root` on it, so no name or link in the
   bundle reaches outside it. An entry outside `files/`, `trash/` and `avatars/` stops the import.
2. The rows go in last, in one transaction: `pg_restore --single-transaction`, into the target's schema, and
   then the migrations run, so a bundle from an older build imports into a newer one. A legacy `quark.db` goes
   through `db.MoveToPostgres` instead.

Ids come back as they were, so a vault item and a chat message still belong to the same account.

When it finishes it prints each table's row count and the files placed. Point the service at the database with
`sudo systemctl edit quark` (`QUARK_DATABASE_URL`), then start it and sign in with an account from the bundle.

## Safety

- **A failed or interrupted import leaves the target uninitialized.** The files are placed before the rows, and
  the rows are one transaction, so until the commit the install has no account. Running the import again writes
  the same files over the ones already placed and starts the copy over.
- **A finished import is not repeated.** The install has accounts after it, so a second run is refused.

## Derived data

Rebuilt rather than copied, as for [the in-place move](postgres-move.md#derived-data):

- **Content search** (`file_content`) is left out of the dump and empty on the target. The server's startup
  backfill extracts it again from the files.
- **Filename search** (`file_index`) is left out too, and walked again from the files when the server starts.

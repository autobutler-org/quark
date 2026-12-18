# Data

Files are the primary data and live on disk. The database holds only what cannot: identity, grants, collections,
job history, and indexes. The rule in `AGENTS.md` is to reach for the database last. The database is SQLite unless
the install is pointed at PostgreSQL; see [The PostgreSQL backend](#the-postgresql-backend).

## Where state lives

```mermaid
flowchart LR
    subgraph datadir["Data dir (storageutil.GetDataDir)"]
        mainDb[("quark.db<br/>main schema, migrated")]
        files[/"files/<br/>user files, per-user homes"/]
        tls[/"self-signed cert + key"/]
    end
    tailscaleState[/"tsnet state<br/>/var/lib/quark/tsnet on Linux"/]
    subgraph usb["Each managed USB drive"]
        driveFiles[/"files + trash"/]
        snapshots[/"backup snapshots"/]
    end
```

| Store              | Opened by                         | Schema source                             |
| ------------------ | --------------------------------- | ----------------------------------------- |
| `quark.db`         | `db.ConnectToDatabase`            | `internal/db/migrations` (golang-migrate) |

It and the backup files a snapshot writes use the pure-Go `modernc.org/sqlite` driver, so the binary cross-compiles without cgo.

## The PostgreSQL backend

The main schema can live in a PostgreSQL database in place of `quark.db` (#2955). Two environment variables
choose it when the server starts, and `db.ConfigFromEnv` is the one place that reads them:

| Variable             | Value                                                                              |
| -------------------- | ---------------------------------------------------------------------------------- |
| `QUARK_DB_BACKEND`   | `sqlite`, also when unset or empty, or `postgres`. Anything else refuses to start  |
| `QUARK_DATABASE_URL` | the PostgreSQL connection URL. Required with `postgres`, ignored with `sqlite`     |

With neither set Quark is on SQLite exactly as it was. With `postgres`, `db.ConnectToDatabase` hands over to
`db.ConnectToPostgres`, which connects through pgx's `database/sql` driver, pins the session to UTC, and runs
the migrations in `internal/db/migrations_postgres/` under golang-migrate's advisory lock. It never repairs or
resets a database. One that does not answer, is marked dirty, is at a version this build does not have, or
already holds tables Quark did not make stops startup with an error saying what was found and what to do, and
is left as it was. It also refuses a server older than PostgreSQL 14, or one running with `fsync` or
`synchronous_commit` off ([Durability](durability.md#postgresql)). The URL carries a password, so the log names
the host, database and user and nothing else.

Only the main schema moves. Files stay on disk. On SQLite, a snapshot writes `chat_backup.db`,
`vault_items_backup.db` and `library_backup.db`; on PostgreSQL, a snapshot writes a custom-format `pg_dump`
(`postgres_backup.dump`) beside the files and restores via `pg_restore` (#4606). Code above `internal/db` holds a
`db.Querier` and does not know which engine answers it.

### What does not work on PostgreSQL yet

This is the one list. A refused feature answers `501 Not Implemented` with a message naming it and its issue
(`db.UnsupportedError`, raised by `db.RequireSQLite`), sends none of its SQLite-only SQL to PostgreSQL, and
leaves the rest of the server serving.

| Feature                                                          | On PostgreSQL today                                                                                      | Issue |
| ---------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- | ----- |
| Choosing the backend from the admin settings                     | Environment variables only                                                                               | #2961 |
| More than one instance on one database                           | Not refused and not safe. See [Running Quark in a Container](../container.md)                            | #2964 |
| The backend test suites                                          | Run on SQLite whatever `DB_BACKEND` says, except `make test/db/postgres`                                 | #2960 |

What does work that might be expected not to: moving an existing install's data from SQLite with
`quark move-to-postgres` ([Moving to PostgreSQL](postgres-move.md)), starting a new install on either backend
from one on either backend with `quark bundle` ([Moving a whole Quark](bundle.md)), the per-account vault itself,
music search (`066_music_search`, `unaccent` + GIN `tsvector`), indexed trigram filename search
(`067_file_index_trgm`, `pg_trgm` GIN), snapshot backups with `pg_dump`/`pg_restore` (`postgres_backup.dump`),
`/health`'s check that the database answers, and the
factory reset an admin asks for (`db.ResetDatabase`), which on PostgreSQL drops
and re-runs the migrations in one transaction and keeps the same tables SQLite's does.

### What behaves differently

- **Timestamps keep microseconds.** SQLite keeps milliseconds where SQL stamps a row (#3170), and whole seconds
  where Go writes a `time.Time`. A handler that prints a time at full precision shows a longer fraction, and
  rows made within one millisecond, which tie on SQLite and come back in insertion order, sort by their real
  order.
- **An id is not reused after a refused insert.** A PostgreSQL sequence moves on even when the insert fails, so
  ids can have gaps where SQLite's would not.
- **A failed statement ends its transaction.** SQLite carries on to the next statement; PostgreSQL refuses every
  one after it. Code inside `db.InTx` returns on an error and never continues past one.
- **There is no single writer.** SQLite lets one transaction write at a time, which is what makes a
  count-then-change guard exact. PostgreSQL at its default `READ COMMITTED` lets two transactions count before
  either commits, so two requests at the same moment can each see the other as the survivor. The last active
  admin (`authutil.guardingAdmins`) and the last holder of a channel's `manage_channel`
  (`chatutil.keepingAnOwner`) take a row lock as their transaction's first statement, a no-op `UPDATE`, so the
  second request waits for the first and counts what it left (#3171). A job lane's limit (`ClaimJob`) is still
  open, and is tracked with the rest of the multi-instance work in #2964.
- **Filename search uses `pg_trgm`.** SQLite answers a query of three or more characters from `file_index_fts`,
  an FTS5 trigram table; PostgreSQL answers it from `idx_file_index_search_name_trgm`, a `pg_trgm` GIN index
  (`067_file_index_trgm`). Both return the same files in the same order (`exerciseFileIndex` in
  `internal/db/pgdb/adapter_test.go`).
- **Content search ranks by another formula.** Both engines find the same files for the same words
  (`TestContentSearchMatchesOnBothEngines` holds them to it): plain text is one phrase, stemmed the English way
  on both (`porter` on SQLite, the `english` configuration on PostgreSQL), and quotes, `OR`, `AND` and `NOT`
  mean the same. The order is not the same. SQLite ranks with FTS5's bm25, which weighs a rare word above a
  common one and saturates how often a word repeats; PostgreSQL's `ts_rank` counts occurrences, divided by the
  log of the text's length, and has no idea how rare a word is across the index. A file that says a word many
  times in a short text comes first on both, but a query of two words, one rare and one common, can put a file
  with only the common word higher on PostgreSQL. The snippet is `ts_headline`'s and shows up to 20 words around
  the match, where FTS5's shows 20 tokens with `…` at a cut. Some queries match differently: English stop
  words (`the`, `and`, `of`) are dropped on PostgreSQL, so a query of only stop words finds nothing; accents
  are kept, where `unicode61` folds them away, so `cafe` does not find `café`; a prefix star (`prog*`) is
  dropped, so it matches the whole word only; a column filter is ignored; and parentheses do not group.

## Main schema

Tables are grouped by the migration that introduced them. Queries live in `sql/queries/*.sql` and are generated
into `internal/db/*.sql.go` by sqlc, which type-checks them against the migrations.

The same queries are also generated for PostgreSQL, into `internal/db/pgdb`, against a second migration set in
`internal/db/migrations_postgres/` (#2955). The tables below are the same on both engines; [`internal/db/AGENTS.md`](../../internal/db/AGENTS.md) says how the two schemas stay in step.

```mermaid
erDiagram
    users ||--o{ sessions : "signs in with"
    users ||--o{ group_members : "belongs to"
    groups ||--o{ group_members : has
    users ||--o{ path_access : "granted (user_id)"
    groups ||--o{ path_access : "granted (group_id)"
    photo_albums ||--o{ photo_albums : "parent_id"
    photo_albums ||--o{ photo_album_items : contains
    book_collections ||--o{ book_collection_items : contains
    file_content ||--|| file_content_fts : "FTS5 external content"
    music_tracks ||--|| music_tracks_fts : "FTS5 external content, SQLite only"
    file_index ||--|| file_index_fts : "FTS5 trigram, SQLite only"

    users { int id  string username  bool is_admin  string status }
    sessions { string token  int user_id  datetime expires_at  datetime last_used_at }
    groups { int id  string name  bool builtin }
    group_members { int group_id  int user_id }
    path_access { string device_serial  string rel_path  int user_id  int group_id  string level }
    photo_albums { int id  int parent_id  string name  string smart_type }
    photo_album_items { int album_id  string device_serial  string rel_path }
    photo_favorites { string device_serial  string rel_path }
    photo_visibility { int user_id  string device_serial  string rel_path  string state }
    photo_rotations { string device_serial  string rel_path  int rotation_quarters }
    photo_edits { string device_serial  string rel_path  string location_state  real latitude  real longitude  int updated_by  datetime taken_at  int taken_offset_minutes }
    photo_key_frames { int user_id  string device_serial  string rel_path  int offset_ms  bool shared  blob image }
    photo_hashes { string device_serial  string rel_path  string dhash  string content_hash }
    photo_backup_devices { int id  int user_id  string client_id  string platform  datetime last_upload_at }
    photo_backup_uploads { int backup_device_id  string device_serial  string rel_path }
    photo_imports { int user_id  string device_serial  string rel_path  datetime imported_at }
    file_content { string serial  string rel_path  string extracted }
    music_tracks { string serial  string rel_path  string title  string album_key }
    book_library { string device_serial  string rel_path  string title  string authors  string series }
    reading_state { int user_id  string device_serial  string rel_path  string locator  real progress  bool finished }
    reading_days { int id  int user_id  string day  string device_serial  string rel_path  string title  int seconds  bool deleted }
    book_annotations { string id  int user_id  string device_serial  string rel_path  string kind  string note }
    book_collections { int id  int user_id  string name  datetime created_at }
    book_collection_items { int collection_id  string device_serial  string rel_path  datetime added_at }
    file_index { string serial  string dir  string name  bool is_dir  int size  int mod_time }
    jobs { int id  string kind  string status  string lane  real progress  int attempts }
    connected_devices { string ip_address  string user_agent  datetime last_seen_at }
    device_names { string device_serial  string display_name }
    vfs_metadata { string namespace  string path  string key  string value }
    vfs_db_entries { string namespace  string path  bool is_dir  blob content }
```

Column lists are abbreviated to what explains a relationship; the migration files are authoritative. Files are
always addressed as `(device_serial, rel_path)`, never by a database id, so moving bytes on disk never needs a
join. `path_access.level` is `read`, `write` or `owner`, and each row names exactly one of a user or a group
(the built-in `everyone` group is seeded by the migration).

| Migration              | Tables                                                                  |
| ---------------------- | ----------------------------------------------------------------------- |
| `001_auth`             | `users`, `sessions`                                                     |
| `002_storage_devices`  | `device_names`, `device_roles`                                          |
| `003_connected_devices`| `connected_devices`                                                     |
| `004_photos`           | `photo_albums`, `photo_album_items`, `photo_rotations`, `photo_favorites`, `photo_hashes` |
| `005_vault`            | `vault_config`, `vault_folders`, `vault_entries`, `vault_location`      |
| `006_file_search`      | `file_content`, `file_content_fts` (FTS5)                               |
| `007_vfs`              | `vfs_metadata`, `vfs_db_entries`                                        |
| `008_unique_album_names` | constraint only                                                       |
| `009_jobs`             | `jobs`                                                                  |
| `010_path_access`      | `groups`, `group_members`, `path_access`                                |
| `011_user_status`      | column change on `users`                                                |
| `012_group_name_nocase`| case-insensitive unique `groups.name`                                   |
| `013_job_owner`        | column change on `jobs`                                                 |
| `014_per_user_photos`  | owner column on `photo_albums`, `photo_favorites`                       |
| `021_calendar`         | `calendars` (one default, Personal), `calendar_events`                  |
| `022_calendar_event_owner` | owner column on `calendar_events`                                   |
| `036_music_library`    | `music_tracks`, `music_tracks_fts` (FTS5, SQLite only)              |
| `037_per_account_vault` | `vault_keys`, `vault_items`                                            |
| `038_drop_household_vault` | drops `005_vault`'s tables                                          |
| `041_content_search`   | PostgreSQL only: `file_content.search_vector` (a generated `tsvector`) and its GIN index; nothing on SQLite |
| `060_photo_visibility` | `photo_visibility`: each account's archived and private photos (#3499) |
| `062_photo_collections` | `rules` column on `photo_albums`, `photo_album_exclusions` (#3570)      |
| `042_feeds`            | `feeds`, `feed_entries`                                                     |
| `046_file_index`       | `file_index`, `file_index_fts` (FTS5 trigram, SQLite only); PostgreSQL's `instr` |
| `057_photo_backup_devices` | `photo_backup_devices`, `photo_backup_uploads`                        |
| `063_photo_tags`       | `photo_tags`, `photo_tag_items`                                         |
| `064_album_auto_add`   | `auto_add`, `auto_add_paused` on `photo_albums`; `auto_added` on `photo_album_items` (#3568) |
| `066_music_search`     | PostgreSQL only: `music_search` text search configuration (`unaccent`) and GIN `tsvector` index on `music_tracks` (#4606); nothing on SQLite |
| `067_file_index_trgm`  | PostgreSQL only: `pg_trgm` extension and GIN trigram index on `file_index.search_name` (#4606); nothing on SQLite |
| `072_photo_edits`      | `photo_edits`: a photo's location set or removed by hand (#4175)         |
| `073_album_cover_and_order` | `cover_item_id` on `photo_albums`, `sort_position` on `photo_album_items`: an album's cover and custom order (#4194) |
| `075_photo_edit_dates` | `taken_at`, `taken_offset_minutes` on `photo_edits`: a photo's corrected capture date and time zone (#4174) |
| `076_photo_key_frames` | `photo_key_frames`: a Live Photo's chosen key photo, shared or one account's own (#4159) |
| `087_photo_imports`    | `photo_imports`: the photos that reached an account by a phone backup or a Google Photos import, and when (#978) |
| `088_calendar_link_keys` | `calendar_link_keys`: each account's calendar link key, stored hashed (#4872) |
| `090_book_library`     | `book_library`: what Quark read from each PDF and EPUB, one row per book file (#4884) |
| `091_calendar_event_people` | `calendar_event_people` and `for_household` on `calendar_events`: who an event is for (#4833) |
| `093_reading_state`    | `reading_state`: each account's place in each book, its progress and whether it is finished (#4847) |
| `094_calendar_event_auto_color` | `color_index` on `calendar_events` may be empty: Automatic, the color of the people an event is for (#4838) |
| `095_book_annotations` | `book_annotations`: each account's bookmarks and highlights in each book, a note optionally on either (#4868) |
| `096_book_collections` | `book_collections` and `book_collection_items`: shelves each account makes for its books (#4894) |
| `097_reading_days`     | `reading_days`: each account's daily reading seconds per book, preserving deleted books under their last known title (#4917) |
| `100_calendar_repeat_rules` | `yearly` repeat and `repeat_interval`, `repeat_weekdays`, `repeat_monthly_by` columns on `calendar_events` (#4814) |
| `101_calendar_event_kind` | `kind` column on `calendar_events`: ordinary (`''`), `birthday` or `anniversary` (#4820) |
| `102_calendar_soft_delete` | `deleted_at` and `deleted_by` on `calendar_events`: 30-day soft delete and restore (#4828) |
| `103_calendar_private` | `private` on `calendar_events`: events visible only to their owner (#4840) |

`music_tracks` (#2982) is a cache built from audio files, not a record: every column is derived, and a rescan
rebuilds it. `music_tracks_fts` is its FTS5 mirror and exists only on SQLite, like `file_content_fts`, whose
PostgreSQL counterpart is the `search_vector` column of `041_content_search`.

`book_library` (#4884) is derived the same way: one row per PDF or EPUB, keyed by `(device_serial, rel_path)`,
holding what `internal/books` read from the book, its Calibre sidecar or its file name. Dropping it loses
nothing; the ingestion pipeline's startup walk rebuilds it, skipping a book whose size, mtime and scanner
version match its row, and file events keep it current. Finding a book by title, author or series is a `LIKE`,
not a full-text index: a library is thousands of rows. A drive whose backfill has finished is recorded in
`settings` as `bookLibraryBackfilled:<serial>`, cleared when the drive goes away. Until then `GET /books`
lists that drive's books from their files, titled from their names (#4886).

`reading_state` (#4847) is a record, not a cache: one row per account and book, keyed by
`(user_id, device_serial, rel_path)` so it joins `book_library` on the file. No row is an unread book, a row with
`finished` false one being read, and `updated_at` is when it was last read. `locator` is opaque to the server,
each reader's own spelling of a place, at most 512 bytes. It lives in the database rather than beside the book
because it is per account and the drive may be read-only or shared. Rows follow a moved file and go with a
deleted one, like `photo_favorites`, and go with a deleted account.

`reading_days` (#4917) is a record beside it: each account's daily reading seconds per book, where `day` is the
reader's local `YYYY-MM-DD` date sent by the client so late-night sessions count for the day the reader expects.
Active rows (`deleted = FALSE`) are uniquely keyed by `(user_id, day, device_serial, rel_path)` through a partial
unique index, so one call clamps to 600 seconds (10 minutes) and each day's total across all books clamps to
86,400 seconds (24 hours). Active rows follow a moved or renamed file (archiving any overwritten destination rows
first). On delete, active rows are archived in place with `deleted = TRUE`, empty `device_serial` and `rel_path`,
and the book's last known title preserved in `title`, so past daily and per-book totals never shrink while a new
file later placed at the same path starts fresh without inheriting old deleted stats. Recording respects each
account's `readingHistoryEnabled` setting (on by default), `DELETE /reading/history` clears only that account's
rows, and every row goes with a deleted account.

`book_annotations` (#4868) is a record beside it: each account's bookmarks and highlights, one row per mark,
keyed by a UUID the client makes so a mark made offline keeps its id when it syncs. A note is a column on either
kind, not a kind of its own. The start and end locators are opaque like `reading_state.locator`; `progress` is
the reader's estimate of where the mark starts and is what lists a book's marks in reading order. `excerpt` is the
marked text, at most 1,000 characters, so a highlight can be re-anchored in a corrected edition and listed
without opening the book; a note holds at most 10,000, and one account keeps at most 10,000 marks in a book.
Every query but the move and the delete-under names the account. Rows follow a moved file, go with a deleted
one, and go with a deleted account.

`book_collections` and `book_collection_items` (#4894) are the shelves one account makes for itself, "Book club"
or "To read on holiday". A collection groups book files its owner may not own or be allowed to move, so it is a
record here, as photo albums are, rather than a folder. Every query but the move and the delete-under names the
account through the collection, so no account reads or changes another's. A person keeps at most 200 collections,
each named in at most 100 characters, unique without case, and holding at most 1,000 books. A book its owner can no
longer read stays in the table and is left out of every answer and count. Items follow a moved file, go with a
deleted one, and go with a deleted account.

`file_index` (#2956) is the filename index, also a cache: one row per file and folder on every device, addressed
as `(serial, dir, name)` rather than `rel_path` so that a folder's subtree is a range of `dir`. The server walks
every device at startup and drops the rows the walk did not write, then keeps it current from file events.
`file_index_fts` is a trigram index over the lowered names, on SQLite only.

`photo_edits` (#4175, [design](../design/photo-metadata-edits.md)) holds corrections to what a photo's own file
says, so the file is never rewritten. Like `photo_rotations` it describes the photo rather than an account: one
row per `(device_serial, rel_path)`, moved with the file and dropped with it. `location_state` `set` places the
photo at `latitude` and `longitude`; `removed` says it has no location, though its EXIF still holds GPS.
`taken_at` is a corrected capture date and `taken_offset_minutes` the time zone it was taken in, NULL when
unknown (#4174); the date in `photo_hashes` stays as the camera's. Reverting an edit clears its columns, so the
EXIF position or the camera's date applies again, and a row is deleted once no edit is left.

`photo_key_frames` (#4159) is the frame of a Live Photo's motion shown in place of its still: the frame's time
and the JPEG a client rendered of it, at most 4 MiB. The photo and its video are never touched. A row with
`shared` set is the choice of an account that may write the photo, which everyone sees; any other row is one
account's own, which wins for that account, and one with no `offset_ms` keeps that account on the camera's still.
The rendered frame lives in the row rather than the thumbnail cache so that a move, a delete and the library
backup carry it with the choice. A thumbnail of the photo, the viewer's preview among them, is cut from it, and
its version names the choice.

`calendar_link_keys` (#4872) holds the key in the link another calendar app subscribes to, one per account.
The key is `<selector>.<secret>`: `selector` finds the row and `secret_hash` is the SHA-256 of the secret, which
is compared in constant time and never stored. The key opens only `GET /calendar/ical`, survives every sign-out,
and stops when it is replaced or deleted, while the account is disabled, and with the account's row. A row with a
NULL `selector` holds no key; migration 088 wrote one for every account that existed then, because the old
link carried a session token and stopped working, and Sync says the link changed until a new one is made.
`last_used_at` is the last read, written at most once a minute, for Sync's "Last read".

`calendar_event_people` (#4833) names the accounts a calendar event is for, one row per event and account, and
`for_household` on `calendar_events` makes an event the whole household's, accounts made later included; a
household event names nobody. An event naming nobody counts as its creator's (`created_by`), so events from
before the table keep their meaning. Both foreign keys cascade: deleting an account takes it off every event and
leaves the events. Naming someone is a label and a filter, never a permission.

An empty `color_index` on `calendar_events` (#4838) is Automatic: the event takes the calendar color of the one
account it is for, its creator's when it names nobody, and the household's neutral color when it is for several
or everyone. Each account's color is `calendarColor` in its `user_settings` JSON, not a column, and an account that
never chose takes one from the order accounts were made. Events stored before keep the color they had.

Extended repeat rules on `calendar_events` (#4814) stay plain columns rather than a general RRULE engine: `repeat`
gains `yearly` (February 29 falls on February 28 in non-leap years), `repeat_interval` steps every `1` to `99`
periods (always `1` on a one-off), `repeat_weekdays` holds a canonical JSON array of `mon`..`sun` for weekly
series (`NULL` repeats on the start's weekday, grouped in Monday-through-Sunday weeks), and `repeat_monthly_by` is
`''` (day of month, skipping months without it), `'weekday'` (the start's 1st–5th weekday of the month), or
`'last_weekday'` (the last such weekday of the month).

`kind` on `calendar_events` (#4820) marks birthday (`'birthday'`) and anniversary (`'anniversary'`) events so the short
form and occurrence age/year labels do not guess from titles; ordinary events store `''`. Both are stored as all-day
yearly events whose starting year is `starts_at`'s year with no separate column: when the year is omitted, `starts_at`
uses the Gregorian leap sentinel year `1604` so February 29 stays valid across PostgreSQL, Go, Dart, JavaScript and
iCalendar.

Deleting a household calendar event sets `deleted_at` and `deleted_by` on `calendar_events` instead of removing the
row (#4828). Every normal read — range listing, single read, iCalendar export and import, reminders, and photo frame
display — filters to `deleted_at IS NULL`, and the unique index on `(calendar_id, external_uid)` is partial over
`deleted_at IS NULL` so re-importing an `.ics` file brings a deleted event back as new. Anyone who can see the
calendar can list deleted events (`GET /calendar/events/deleted`) and restore one (`POST /calendar/events/{id}/restore`)
within 30 days; an hourly `calendar-deleted-purge` maintenance loop permanently removes rows deleted more than 30 days
ago. Deleting an account clears `deleted_by` (`ON DELETE SET NULL`) and leaves the deleted event.

`private` on `calendar_events` (#4840) makes an event exist only for its owner (`created_by`): every read, list,
iCalendar export/subscription link, import, reminder, photo frame display session, recently deleted list/restore, and
write path excludes it for every other account, admins included, answering single-event reads and writes with `404`.
An event with no owner, or one for the household or naming anyone besides its owner, cannot be private. Deleting an
owner sets `created_by` to `NULL` while leaving `private` true, so an orphaned private event stays hidden from everyone
rather than becoming public. Database backups (`pg_dump` and bundles) hold private calendar events in `calendar_events`
like everything else, unchanged (#3988).

`photo_tags` (#3567) is the words an account types onto photos, and `photo_tag_items` says which photos carry
each one: a pointer by `(device_serial, rel_path)`, like an album item. Nothing is read from the image and the file
is never touched. A tag belongs to the account that made it, and `name_key` is its folded spelling, computed in Go,
so "Garden" and "garden" are one tag on both engines. Whoever can open a photo sees its tags; only the owner changes
them. The rows follow a file that is moved or renamed in Quark and are dropped when it is deleted, as favorites are.

`feeds` (#3714) is one account's feed subscriptions. Each row belongs to one account and nothing is shared, so
a later unread count has one owner. `url` is the feed address and may carry a private token: it is checked for
a public http or https address before anything is fetched, and errors and events never repeat it. `name` is the
account's own label; `title` is the publisher's title. `folder` is the one label the account files the feed
under. `feed_entries` holds items once a feed is read; this migration only creates the table.

A rule-based collection (#3570) is a `photo_albums` row whose `rules` column holds its rules as JSON: a date
range, folders, folder names, favorites, the account's own tags, file types and file-name patterns. The tag rule
(#4541) stores tag ids, not names, so renaming a tag needs no rewrite of any rule, and a deleted tag's id matches
nothing until the rules are next saved, which drops it along with any id that is not the account's. A listing
reads only the owner's `photo_tag_items`, so another account's tag on the same photo never counts. The size and
shape rule (#4540) bounds a photo's width and height and its aspect ratio, give or take a tolerance, and reads
them from `photo_hashes.width` and `height` (migration 077): the upright size the library index takes from the
headers in the same pass as `media_kinds`, NULL until a file has been read and 0 when its headers give no size.
A photo of unknown size never matches it. Its members are not stored. Each
listing works them out from the photo library, so a collection never moves or copies a file and shows only what
the account can open. The Screenshots and Documents presets set `smart_type` too, which keeps one of each per
account. `photo_album_exclusions` holds the photos taken out of a collection by hand, by drive and path, and
follows a file when it moves. Converting a collection clears `rules` and `smart_type` and writes its members to
`photo_album_items`, so it becomes an ordinary album.

An ordinary album can also fill itself (#3568). Its `auto_add` column holds a rule as JSON, a range of capture
days, a set of folders or whole drives, and the names of the owner's own photo tags (#4568), and `auto_add_paused`
keeps the rule without running it. A tag name is matched by its `photo_tags.name_key` among the owner's tags only,
so another account's tag of the same name never matches, and a renamed tag no longer does. Unlike a
collection's, these members are stored: `pkg/util/autoaddutil` runs each rule as its owner, after file events,
after `photo_tags_changed`, and when the rule is set, and writes the matching photos the owner can open and keeps in their library to
`photo_album_items` with `auto_added` set. Those rows are the rule's log. A photo taken out of such an album gets a
`photo_album_exclusions` row too, which the insert checks in the same statement, so the rule never puts it back.

`photo_backup_devices` (#3569) is the backup record: one row per device an account copies photos from, named by
an id the app makes up on that device, with when it last copied a photo and what it last said its own photo
library holds. `photo_backup_uploads` has one row per photo a device copied, keyed by where the photo is. A
delete drops the row and a move carries it, as for a favorite, so counting the rows counts photos on the Quark and
not uploads once made. The newest capture date comes from joining them to `photo_hashes.taken_at`. Neither table
is a cache: nothing on disk says which device a photo came from.

`photo_imports` (#978) is one row per photo that reached an account on its own, by a phone copying it for the first
time or by a Google Photos import storing it, with when it arrived. A delete drops it and a move carries it, as
for a backup record. It feeds the account's To-Do collection: a collection whose `imported` rule keeps the photos
that arrived inside its review window, so a photo leaves To-Do by the clock with nothing deleted or rewritten. A
photo uploaded by hand, or already on the Quark when the table was made, has no row.

Migrations are numbered, gap-free and paired; `make check/migrations` fails a PR whose number is at or below
`main`'s highest, because golang-migrate would silently skip it on upgraded devices. It also fails a migration
above PostgreSQL's `032_baseline` that one engine's set has and the other's does not.

The migrations run up on every start, and startup never empties a database to get there (#3127).
`classifyMigrationState` reads the version recorded in `schema_migrations` and `initSchema` acts on what it finds:

| Recorded state                                             | What startup does                                         |
| ---------------------------------------------------------- | --------------------------------------------------------- |
| Nothing, or a version of this set on this set's schema     | Runs the migrations up                                    |
| A version above this build's highest (a downgrade)         | Refuses to start; the database is not touched             |
| The dirty flag (a migration was interrupted or failed)     | Refuses to start; the database is not touched             |
| A version from the numbering before #1758                  | Renames `quark.db` to `quark.db.stale-<UTC time>` and starts on a fresh database, at first-run setup |
| Anything else                                              | Refuses to start; the database is not touched             |

A refusal exits non-zero with an error that names the database file, the recorded version and this build's
highest, and says what to do: which build to install, or the `sqlite3` statements that clear a dirty flag, and
the `mv` that sets the database aside by hand for a fresh start. Under systemd (`Restart=always`) or
`docker run --restart` the process is started again into the same error, which is in the journal
(`journalctl -u quark`) or the container log; systemd stops retrying if its start limit is reached. Emptying a
database is left to the reset an admin asks for (JN-ST-027).

## Access control

`accessutil` answers "may this principal reach this path?". Grants are keyed by `(device serial, canonical
path)` and are additive down the tree: a path's level is the highest level granted on it or any ancestor.
Admins bypass the table, so a path with no grant is admin-only. Every account gets a home directory and an owner
grant on it; `repairHomes` restores that at startup for accounts that predate it.

```mermaid
flowchart TD
    q{{"can user read /photos/2024/a.jpg<br/>on device S?"}} --> adm{admin?}
    adm -- yes --> allow([allow])
    adm -- no --> load["Load(principal): user + group rows, once per request"]
    load --> walk["walk /photos/2024/a.jpg → /photos/2024 → /photos → /"]
    walk --> max["highest level granted on any ancestor"]
    max --> cmp{"≥ read?"}
    cmp -- yes --> allow
    cmp -- no --> deny([deny / filter out])
```

## Virtual filesystem

`pkg/vfs` puts one interface over every place bytes can live. Handlers and services ask the registry for a
namespace. The server registers one per managed device: `files` for the internal drive and `files:<serial>` for
each USB drive (`vfs.FilesNamespace`), each a `StorageServiceVFS` rooted at that device's files directory. The
storage service finds the devices; it has no file operations of its own, and the disk work behind a device
namespace (listing, walking, moving, the trash) is private to `pkg/vfs`.

The compiler keeps the storage service's file operations out of reach; `scripts/check-go-structure.bash` covers
what it cannot see, a path built by hand. Handlers may not import `os`, and the files directory, a namespace's
host path (`vfs.HostPather`, for external tools such as the dcraw and exiftool fallback for a RAW with no
embedded preview) and `os` file calls under `pkg/util/`
are each confined to a commented allowlist in that script. The packages on the `os` list own data outside the
user's files: the thumbnail cache, upload and transcode staging, settings, system configuration.

```mermaid
classDiagram
    class VFS {
        <<interface>>
        List(ctx, path, filter) []FileInfo
        Stat(ctx, path) FileInfo
        Open(ctx, path) File
        Write(ctx, path, io.Reader, opts)
        Delete(ctx, path, opts)
        MkdirAll(ctx, path)
        Move(ctx, src, dst)
        Copy(ctx, src, dst, opts)
        Watch(ctx, path) chan WatchEvent
    }
    class HostPather {
        <<interface>>
        HostPath(ctx, path) string
    }
    class FileMover {
        <<interface>>
        MoveFileIn(ctx, srcAbs, path, opts)
    }
    class Trasher {
        <<interface>>
        Trash(ctx, paths, opts) []TrashedItem
        ListTrash(ctx) []TrashItem
        RestoreTrash(ctx, refs) []RestoredItem
        DeleteTrash(ctx, refs) []string
    }
    class Registry {
        Register(Namespace, VFS)
        Get(id) VFS
    }
    class MetadataStore {
        <<interface>>
        per-path JSON metadata
    }
    VFS <|.. LocalVFS : host directory
    VFS <|.. MemVFS : tests
    VFS <|.. StorageServiceVFS : managed devices
    HostPather <|.. LocalVFS
    HostPather <|.. StorageServiceVFS
    FileMover <|.. LocalVFS
    FileMover <|.. StorageServiceVFS
    Trasher <|.. StorageServiceVFS
    Registry o-- VFS
    MetadataStore <|.. SQLiteMetadataStore : vfs_metadata
```

Every implementation keeps one contract, which `pkg/vfs/conformance_test.go` holds them to:

- `Open` returns a `vfs.File` — a reader that also seeks and reads at an offset — so range requests, zip listing
  and image decoding take it directly. The disk-backed namespaces hand back an `*os.File`.
- Paths are relative and slash-separated, with no leading or trailing slash: `accessutil.Canonical`'s form.
- `Stat` and `Open` return `ErrNotFound` only for a path that does not exist; a permission failure is
  `ErrPermissionDenied`, and `Open` on a directory is `ErrIsDirectory`.
- `Write` with `IfNoneMatch: "*"` refuses a taken name with `ErrConflict`, atomically, so two racing writers
  cannot both win. `Copy` within a namespace and `vfs.CopyBetween` across two stream through that same write
  path, so a copy is never visible half-written.
- `Delete` of a non-empty directory without `Recursive` is `ErrNotEmpty`.
- `HostPather` gives a host-backed namespace's path to an external process (a video's keyframe decoder, or
  dcraw and exiftool for a RAW with no embedded preview) or to symlink resolution. A RAW's preview itself is
  read through `Open` (#4198). It is never a way around `Open`.
- `Trasher` is the trash of a device namespace. A user delete moves an item there; `Delete` stays the permanent
  removal. A trashed item keeps an address, `.trash/<trash name>/...`, which `Stat`, `Open` and `HostPath`
  resolve into the trash beside the device's files directory.

## The vault

Each account has a vault of its own, encrypted on the client (#3456). `vault_keys` holds the account's vault key,
wrapped under its password and, when the user gave it at setup or the account has had a new phrase since, its
recovery phrase; `vault_items` holds the items as ciphertext under that key. Entries and folders are both items:
what an item is, and its name, URL, username, password, notes, two-factor secret and folder, all live inside the
ciphertext, so no column says anything about the content. Every query in `sql/queries/vault.sql` takes the
account's `user_id`, so no call, an admin's included, reaches another account's rows. The Quark never sees a key or
a plaintext: the app derives and opens everything ([Chat security](../chat-security.md#split-keys-2430) has the key
derivation). On SQLite a snapshot copies both tables as they are into `vault_items_backup.db`, and
`backup.ImportVault` restores them; on PostgreSQL they are in the operator's database backup
([Backup](backup.md#on-postgresql)). The household vault of `005_vault`, one master password for everyone, is
dropped by `038_drop_household_vault`.

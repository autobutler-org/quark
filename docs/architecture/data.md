# Data

Files are the primary data and live on disk. The database holds only what cannot: identity, grants, collections,
job history, and indexes. The rule in `AGENTS.md` is to reach for the database last. The database is PostgreSQL; see
[The database](#the-database).

## Where state lives

```mermaid
flowchart LR
    mainDb[("PostgreSQL<br/>main schema, migrated")]
    subgraph datadir["Data dir (storageutil.GetDataDir)"]
        files[/"files/<br/>user files, per-user homes"/]
        tls[/"self-signed cert + key"/]
    end
    tailscaleState[/"tailscaled node state<br/>/var/lib/tailscale, owned by the daemon"/]
    subgraph usb["Each managed USB drive"]
        driveFiles[/"files + trash"/]
        snapshots[/"backup snapshots"/]
    end
```

| Store      | Opened by              | Schema source                                    |
| ---------- | ---------------------- | ------------------------------------------------ |
| PostgreSQL | `db.ConnectToDatabase` | `internal/db/migrations` (embedded, `migrate.go`) |

Remote access keeps its state in two places. The host's `tailscaled` daemon holds the node and machine keys in its own
state directory, and Quark never reads that directory: it asks the daemon over the LocalAPI socket
(`internal/settings/localapi.go`). The `settings` table holds the on/off choice, which connection service the Quark uses
(`remoteAccessMode`, `remoteAccessControlUrl`, `remoteAccessProvisioningUrl`, `remoteAccessAuthMode`), and the household
credential used to pair phones. An auth key an admin types in is passed to `tailscaled` and not stored.

## The database

The main schema lives in PostgreSQL. `db.ConfigFromEnv` is the one place that reads its location:

| Variable             | Value                                                                  |
| -------------------- | ---------------------------------------------------------------------- |
| `QUARK_DATABASE_URL` | the PostgreSQL connection URL. Unset or empty refuses to start         |

`db.ConnectToDatabase` hands over to `db.ConnectToPostgres`, which connects through pgx's `database/sql` driver,
pins the session to UTC, and runs the migrations in `internal/db/migrations/` under a PostgreSQL advisory lock.
It never repairs or resets a database. One that does not answer, has a dirty legacy `schema_migrations` row, or
already holds tables Quark did not make stops startup with an error saying what was found and what to do, and
is left as it was. It also refuses a server older than PostgreSQL 14, or one running with `fsync` or
`synchronous_commit` off ([Durability](durability.md#postgresql)). The URL carries a password, so the log names
the host, database and user and nothing else.

Only the main schema is in the database. Files stay on disk. A snapshot backup writes a custom-format `pg_dump`
(`postgres_backup.dump`) beside the files and restores it with `pg_restore` (#4606). Code above `internal/db`
holds a `db.Querier`.

A data directory from a build that ran on SQLite holds `quark.db`. `quark serve` moves its rows into an empty
PostgreSQL database on start, verifies them, and archives the file
([Moving to PostgreSQL](postgres-move.md)). `modernc.org/sqlite`, imported only by that move, is the last SQLite
code in the binary.

### PostgreSQL behavior to keep in mind

- **Timestamps keep microseconds.** Rows made within one millisecond sort by their real order.
- **An id is not reused after a refused insert.** A PostgreSQL sequence moves on even when the insert fails, so
  ids can have gaps.
- **A failed statement ends its transaction.** PostgreSQL refuses every statement after it. Code inside
  `db.InTx` returns on an error and never continues past one.
- **There is no single writer.** At the default `READ COMMITTED`, two transactions can count before either
  commits, so two requests at the same moment can each see the other as the survivor. The last active admin
  (`authutil.guardingAdmins`) and the last holder of a channel's `manage_channel` (`chatutil.keepingAnOwner`)
  take a row lock as their transaction's first statement, a no-op `UPDATE`, so the second request waits for the
  first and counts what it left (#3171). A job lane's limit (`ClaimJob`) is tracked with the rest of the
  multi-instance work in #2964.
- **Filename search uses `pg_trgm`.** A query of three or more characters is answered from
  `idx_file_index_search_name_trgm`, a `pg_trgm` GIN index (`067_file_index_trgm`).
- **Content search ranks with `ts_rank`.** Plain text is one phrase, stemmed with the `english` configuration,
  and quotes, `OR`, `AND` and `NOT` are translated for `websearch_to_tsquery`. `ts_rank` counts occurrences,
  divided by the log of the text's length, and has no idea how rare a word is across the index, so a query of
  two words, one rare and one common, can put a file with only the common word first. The snippet is
  `ts_headline`'s and shows up to 20 words around the match. English stop words (`the`, `and`, `of`) are
  dropped, so a query of only stop words finds nothing; accents are kept, so `cafe` does not find `café`; a
  prefix star (`prog*`) is dropped, so it matches the whole word only; a column filter is ignored; and
  parentheses do not group.

## Main schema

Tables are grouped by the migration that introduced them. Queries live in `sql/queries/*.sql` and are generated
into `internal/db/*.sql.go` by sqlc, which type-checks them against the migrations. [`internal/db/AGENTS.md`](../../internal/db/AGENTS.md) has the rules for migrations.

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

    users { int id  string username  bool is_admin  string status }
    sessions { string token  int user_id  datetime expires_at  datetime last_used_at }
    groups { int id  string name  bool builtin }
    group_members { int group_id  int user_id }
    path_access { string device_serial  string rel_path  int user_id  int group_id  string level }
    published_folders { string slug  string device_serial  string rel_path }
    photo_albums { int id  int parent_id  string name  string smart_type }
    photo_album_items { int album_id  string device_serial  string rel_path }
    photo_favorites { string device_serial  string rel_path }
    photo_visibility { int user_id  string device_serial  string rel_path  string state }
    photo_rotations { string device_serial  string rel_path  int rotation_quarters }
    photo_edits { string device_serial  string rel_path  string location_state  real latitude  real longitude  int updated_by  datetime taken_at  int taken_offset_minutes }
    photo_key_frames { int user_id  string device_serial  string rel_path  int offset_ms  bool shared  blob image }
    photo_hashes { string device_serial  string rel_path  string dhash  string content_hash }
    file_hashes { string device_serial  string rel_path  string content_hash  int file_size  int mod_time }
    photo_backup_devices { int id  int user_id  string client_id  string platform  datetime last_upload_at }
    photo_backup_uploads { int backup_device_id  string device_serial  string rel_path }
    computer_backups { int id  int user_id  string client_id  string name  int files_left  datetime reported_at }
    photo_imports { int user_id  string device_serial  string rel_path  datetime imported_at }
    file_content { string serial  string rel_path  string extracted }
    music_tracks { string serial  string rel_path  string title  string album_key }
    book_library { string device_serial  string rel_path  string title  string authors  string series }
    book_edits { string device_serial  string rel_path  string title  string authors  string series  real series_index  bytes cover  string cover_version  int updated_by }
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

The household's shared photo library (#4181) has no table. The `photos.sharedLibrary` row of `settings` holds the id
of the group that shares it, and the library is the folder `groups/<group name>/Shared library`, worked out from the
group's current name. `internal/sharedlibrary` sets it and moves photos in and out.

| Migration              | Tables                                                                  |
| ---------------------- | ----------------------------------------------------------------------- |
| `032_baseline`         | every table that existed when the migration set starts: `users`, `sessions`, `device_names`, `device_roles`, `connected_devices`, the photo tables, `file_content`, `vfs_metadata`, `vfs_db_entries`, `jobs`, `groups`, `group_members`, `path_access`, `calendars`, `calendar_events`, and more |
| `036_music_library`    | `music_tracks`                                                          |
| `037_per_account_vault` | `vault_keys`, `vault_items`                                            |
| `038_drop_household_vault` | drops `005_vault`'s tables                                          |
| `041_content_search`   | `file_content.search_vector` (a generated `tsvector`) and its GIN index |
| `060_photo_visibility` | `photo_visibility`: each account's archived and private photos (#3499) |
| `062_photo_collections` | `rules` column on `photo_albums`, `photo_album_exclusions` (#3570)      |
| `042_feeds`            | `feeds`, `feed_entries`                                                     |
| `046_file_index`       | `file_index`                                                            |
| `057_photo_backup_devices` | `photo_backup_devices`, `photo_backup_uploads`                        |
| `063_photo_tags`       | `photo_tags`, `photo_tag_items`                                         |
| `064_album_auto_add`   | `auto_add`, `auto_add_paused` on `photo_albums`; `auto_added` on `photo_album_items` (#3568) |
| `066_music_search`     | `music_search` text search configuration (`unaccent`) and GIN `tsvector` index on `music_tracks` (#4606) |
| `067_file_index_trgm`  | `pg_trgm` extension and GIN trigram index on `file_index.search_name` (#4606) |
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
| `106_published_folders` | `published_folders`: folders served as websites at `/sites/<slug>/` (#1754) |
| `108_book_edits`       | `book_edits`: a book's title, authors and series corrected by hand (#5228) |
| `109_book_edit_covers` | `book_edits.cover` and `cover_version`: a cover chosen for a book (#5229) |
| `125_audit_events`     | `audit_events`: the append-only audit log of administrative and cross-account actions (#5416) |
| `129_audit_event_reads` | `audit_event_reads`: the newest audit event each account has looked at, so its bell notice clears (#5448) |
| `134_file_hashes`      | `file_hashes`: the SHA-256 of files that are not library photos or videos (#5577) |
| `135_computer_backups` | `computer_backups`: what each of an account's computers last said about its folder backup (#5579) |

`published_folders` (#1754) holds one row per folder `internal/sites` serves without a sign-in. The rows follow a moved
folder and go with a deleted one in the same transaction as `path_access` (`accessutil.MoveRows` and `DeleteRows`).
A marker file in the folder would not do: anyone with write access to it could publish it. Sites share the app's
origin, so every response but a PDF carries `Content-Security-Policy: sandbox` without `allow-same-origin`; without
it a published page could read a signed-in visitor's session.

`music_tracks` (#2982) is a cache built from audio files, not a record: every column is derived, and a rescan
rebuilds it. Its search index is the GIN `tsvector` of `066_music_search`; content search's is the
`search_vector` column of `041_content_search`.

`book_library` (#4884) is derived the same way: one row per PDF or EPUB outside the trash and backup folders
(`Computer backup` in a home included, #5586), keyed by `(device_serial, rel_path)`,
holding what `internal/books` read from the book, its Calibre sidecar or its file name. Dropping it loses
nothing; the ingestion pipeline's startup walk rebuilds it, skipping a book whose size, mtime and scanner
version match its row, and file events keep it current. Finding a book by title, author or series is a `LIKE`,
not a full-text index: a library is thousands of rows. A drive whose backfill has finished is recorded in
`settings` as `bookLibraryBackfilled:<serial>`, cleared when the drive goes away. Until then `GET /books`
lists that drive's books from their files, titled from their names (#4886).

`book_edits` (#5228, [design](../design/book-corrections.md)) holds what a person corrected in a book's title, authors
and series, so the file is never rewritten. It is a record about the book, not an account: one row per
`(device_serial, rel_path)`, and NULL in a column means that field was not corrected. A correction is laid over the
book's own details as `internal/books` writes the `book_library` row, in the same transaction, so a scan running at
that moment cannot put the old title back, and `book_library` can still be dropped and rebuilt. Rows follow a renamed
or moved book, between drives too, and stay when a drive is unplugged. A trashed book keeps its row under
`.trash/<trash name>`: restoring moves it back, and deleting from the trash, emptying it, or the 30-day purge drops
it. A row is deleted once no correction is left in it. `cover` (#5229) is a picture someone chose, as a JPEG the Quark
encoded, at most 1,600 px on its long side. `cover_version` is a hash of it: `book_library.cover_path` holds the same
value while the chosen cover is the one shown, and the app puts it in the thumbnail address, so a new cover is never
hidden by an old one in a cache.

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
marked text, at most 1,000 characters, so a bookmark or highlight can be re-anchored in a corrected edition and listed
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
`067_file_index_trgm` adds a `pg_trgm` index over its lowered names.

`file_hashes` (#5577) is how the Quark recognizes a file it already holds: the SHA-256 of every file that is not a
library photo or video, whose hashes stay in `photo_hashes`. `POST /files/known-hashes` reads both tables and answers
only for a file the account can read, outside the trash, that still has the size and modified time it was hashed with
(`file_size`, `mod_time`). An upload stores its hash as it lands. `files.HashFiles` fills in the rest in the
background a minute after something changes: it reads what is missing from `file_index` a page at a time, hashes one
file at a time and rests as long as it reads. Photos and videos wait for the library's own pass, and it reads only
those that pass left with no size or modified time to check. Documents are not rows in `photo_hashes` because
duplicate detection and `POST /photos/known-hashes` read every row there. They are not columns on `file_index` because
its rows go when a drive is unplugged, and filling them again reads the whole drive. Rows follow a moved file and go
with a deleted one; one whose file went away behind Quark's back is dropped after the next walk of its drive.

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
so "Garden" and "garden" are one tag. Whoever can open a photo sees its tags; only the owner changes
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

`computer_backups` (#5579) is the same kind of record for folder backup: one row per computer an account backs up
folders from, holding only its last report. It has counts and dates, never the name of a file or folder, which stay on
the computer. `internal/computers` works out the state it answers with (`upToDate`, `stalled` and so on) from the
row, the Quark's clock and whether the storage device is attached. A row goes with its account.

`photo_imports` (#978) is one row per photo that reached an account on its own, by a phone copying it for the first
time or by a Google Photos import storing it, with when it arrived. A delete drops it and a move carries it, as
for a backup record. It feeds the account's To-Do collection: a collection whose `imported` rule keeps the photos
that arrived inside its review window, so a photo leaves To-Do by the clock with nothing deleted or rewritten. A
photo uploaded by hand, or already on the Quark when the table was made, has no row.

Migrations are numbered, gap-free and paired, starting at `032_baseline`; `make check/migrations` fails a PR
whose number is at or below `main`'s highest, so an upgraded device never skips one.

The migrations run up on every start, each in its own transaction with its row in `quark_migrations`, and
startup never empties a database to get there (#3127). `runMigrations` (`internal/db/migrate.go`) acts on what
it finds:

| What the database holds                                              | What startup does                                     |
| -------------------------------------------------------------------- | ----------------------------------------------------- |
| No tables, or `quark_migrations` at or below this build's highest    | Runs the missing migrations up                        |
| A `quark_migrations` version above this build's highest              | Serves as it is, without migrating (#2970)            |
| A clean legacy golang-migrate `schema_migrations` table              | Records those versions in `quark_migrations`, then runs the rest |
| A dirty legacy `schema_migrations` row                               | Refuses to start; the database is not touched         |
| Tables but neither migrations table                                  | Refuses to start; the database is not touched         |

A refusal exits non-zero with an error that names the database and says what to do. Under systemd
(`Restart=always`) or `docker run --restart` the process is started again into the same error, which is in the
journal (`journalctl -u quark`) or the container log; systemd stops retrying if its start limit is reached.
Emptying a database is left to the reset an admin asks for (JN-ST-027).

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

The compiler keeps the storage service's file operations out of reach; the `depguard` rules in `.golangci.yml`
cover what it cannot see. Handlers may not import `os`, and `os` file calls are confined to a commented
allowlist there; a namespace's host path (`vfs.HostPather`) is for external tools such as the dcraw and
exiftool fallback for a RAW with no embedded preview. The packages on the `os` list own data outside the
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
    VFS <|.. LocalVFS : host directory
    VFS <|.. MemVFS : tests
    VFS <|.. StorageServiceVFS : managed devices
    HostPather <|.. LocalVFS
    HostPather <|.. StorageServiceVFS
    FileMover <|.. LocalVFS
    FileMover <|.. StorageServiceVFS
    Trasher <|.. StorageServiceVFS
    Registry o-- VFS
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
derivation). On iOS and Android, users who opt into biometric unlock can also cache the unwrapped vault key in the
platform keystore and mirror the server's ciphertext locally for native password autofill without changing what the
server stores or sees ([Native password autofill](native-autofill.md)). Both tables are in the database backup ([Backup](backup.md#the-database-dump)). The household vault of `005_vault`, one master password for everyone, is
dropped by `038_drop_household_vault`.

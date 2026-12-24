-- Book library (#4884). internal/books owns the rows; the ingestion pipeline
-- keeps them current.
--
-- A path and the books under it are matched with substr rather than LIKE, so
-- a '%' or '_' in a name is not a wildcard. The same shape as music.sql.

-- UpsertBook inserts a book or replaces the row already stored for that file.
-- The id is stable across a replacement, so it orders books by when they were
-- first added.
-- name: UpsertBook :exec
INSERT INTO book_library (
    device_serial, rel_path, format, title, sort_title, authors, author_sort,
    series, series_index, language, publisher, published, description,
    identifiers, page_count, cover_kind, cover_path, koreader_hash, filename_md5,
    size, mtime, scanner_version, indexed_at
) VALUES (
    sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(format), sqlc.arg(title),
    sqlc.arg(sort_title), sqlc.arg(authors), sqlc.arg(author_sort), sqlc.arg(series),
    sqlc.arg(series_index), sqlc.arg(language), sqlc.arg(publisher), sqlc.arg(published),
    sqlc.arg(description), sqlc.arg(identifiers), sqlc.arg(page_count), sqlc.arg(cover_kind),
    sqlc.arg(cover_path), sqlc.arg(koreader_hash), sqlc.arg(filename_md5),
    sqlc.arg(size), sqlc.arg(mtime), sqlc.arg(scanner_version),
    CURRENT_TIMESTAMP
)
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    format          = excluded.format,
    title           = excluded.title,
    sort_title      = excluded.sort_title,
    authors         = excluded.authors,
    author_sort     = excluded.author_sort,
    series          = excluded.series,
    series_index    = excluded.series_index,
    language        = excluded.language,
    publisher       = excluded.publisher,
    published       = excluded.published,
    description     = excluded.description,
    identifiers     = excluded.identifiers,
    page_count      = excluded.page_count,
    cover_kind      = excluded.cover_kind,
    cover_path      = excluded.cover_path,
    koreader_hash   = excluded.koreader_hash,
    filename_md5    = excluded.filename_md5,
    size            = excluded.size,
    mtime           = excluded.mtime,
    scanner_version = excluded.scanner_version,
    indexed_at      = excluded.indexed_at;

-- The unchanged-file check. A file whose size, mtime and scanner_version still
-- match its row is not opened. Get is one path; List is every path on a
-- device, one read for a whole backfill pass.
-- name: GetBookScanState :one
SELECT size, mtime, scanner_version
FROM book_library
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- name: ListBookScanStates :many
SELECT rel_path, size, mtime, scanner_version
FROM book_library
WHERE device_serial = sqlc.arg(device_serial)
ORDER BY rel_path;

-- DeleteBook drops the one row for a file, nothing under it: a backfill's
-- unseen rows.
-- name: DeleteBook :exec
DELETE FROM book_library
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- DeleteBooksUnder drops the book at rel_path, and every book under it when
-- rel_path is a folder.
-- name: DeleteBooksUnder :execrows
DELETE FROM book_library
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveBooks rewrites rel_path for old_rel_path and everything under it. A
-- cover_path beside a moved book (a Calibre sidecar) moves with it. The caller
-- clears the destination first; a row already there fails the statement on
-- the unique (device_serial, rel_path).
-- name: MoveBooks :execrows
UPDATE book_library
SET
    rel_path = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(book_library.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1),
    filename_md5 = CASE
        WHEN book_library.format = 'audiobook' THEN ''
        ELSE md5(regexp_replace(CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(book_library.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1), '^.*/', ''))
    END,
    cover_path = CASE
        WHEN book_library.cover_kind IN ('sidecar', 'audio')
            AND (
                book_library.cover_path = CAST(sqlc.arg(old_rel_path) AS TEXT)
                OR substr(book_library.cover_path, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
            )
        THEN CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(book_library.cover_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
        ELSE book_library.cover_path
    END
WHERE
    book_library.device_serial = sqlc.arg(device_serial)
    AND (
        book_library.rel_path = CAST(sqlc.arg(old_rel_path) AS TEXT)
        OR substr(book_library.rel_path, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
    );

-- DeleteBooksBySerial drops a device's books when the drive goes away.
-- name: DeleteBooksBySerial :execrows
DELETE FROM book_library
WHERE device_serial = sqlc.arg(device_serial);

-- GetBookByID returns one indexed book by its stable primary key. Used by
-- OPDS (#4921) so catalog URLs never leak internal folder paths or drive
-- serials. The caller enforces accessutil.Access on (device_serial, rel_path).
-- name: GetBookByID :one
SELECT *
FROM book_library
WHERE id = sqlc.arg(id);

-- ListBooksByKOReaderHash returns non-audiobook indexed books on mounted
-- drives whose partial-MD5 hash matches koreader_hash, ordered by stable id
-- for deterministic duplicate resolution (#4922). Callers enforce
-- accessutil.Access on each row.
-- name: ListBooksByKOReaderHash :many
SELECT *
FROM book_library
WHERE koreader_hash = CAST(sqlc.arg(koreader_hash) AS TEXT)
    AND koreader_hash <> ''
    AND format <> 'audiobook'
    AND device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
ORDER BY id ASC;

-- ListBooksByFilenameMD5 returns non-audiobook indexed books on mounted
-- drives whose basename MD5 matches filename_md5, ordered by stable id
-- (#4922). Callers enforce accessutil.Access and refuse ambiguous matches.
-- name: ListBooksByFilenameMD5 :many
SELECT *
FROM book_library
WHERE filename_md5 = CAST(sqlc.arg(filename_md5) AS TEXT)
    AND filename_md5 <> ''
    AND format <> 'audiobook'
    AND device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
ORDER BY id ASC;

-- ListBooks is a page of the library for one account, sorted, filtered and
-- joined with that account's reading_state (#4847). sort is 'title',
-- 'author', 'added' (newest first), 'recent' (last read first, then newest
-- added; unread books after every read one), or 'series' (series_index
-- ascending with unnumbered books last, then sort_title). Each row carries its
-- sort key as (key_author, key_first, key_second, key_title, id), and a page
-- starts after the key named by the after_ arguments, so a page boundary holds
-- while books are added and the order never repeats a book. Empty text, the
-- minimum bigint and zeros sort before every row: the first page.
--
-- pattern is a lowercased LIKE pattern with '\' escaping (books.LikePattern),
-- matched against the title, the authors and the series; '%' matches every
-- book. format is '' for every format, 'comic' for cbz/cbr/cb7/cbt, or
-- 'kindle' for mobi/azw3. author and series, when non-empty, match exact names
-- without case. exclude_audiobooks drops format = 'audiobook'. status is ''
-- for every book, or 'unread' (no reading_state row), 'reading' (a row, not
-- finished) or 'finished'. serials is a JSON array of the device serials to
-- list. Access is the caller's to check: a non-admin pages through this in
-- batches and keeps the books it can read.
-- name: ListBooks :many
SELECT listed.*
FROM (
    SELECT
        book_library.*,
        CAST(CASE
            WHEN book_library.format = 'audiobook' THEN
                CASE
                    WHEN COALESCE(playback_state.watched, FALSE) THEN 1.0
                    WHEN COALESCE(playback_state.duration_ms, 0) > 0 THEN LEAST(1.0, GREATEST(0.0, CAST(playback_state.position_ms AS DOUBLE PRECISION) / CAST(playback_state.duration_ms AS DOUBLE PRECISION)))
                    ELSE 0.0
                END
            ELSE COALESCE(reading_state.progress, 0)
        END AS DOUBLE PRECISION) AS progress,
        CAST(CASE
            WHEN book_library.format = 'audiobook' THEN COALESCE(playback_state.watched, FALSE)
            ELSE COALESCE(reading_state.finished, FALSE)
        END AS BOOLEAN) AS finished,
        reading_state.updated_at AS last_read,
        playback_state.updated_at AS playback_last_read,
        CAST(CASE WHEN CAST(sqlc.arg(sort) AS TEXT) = 'author' THEN LOWER(book_library.author_sort) ELSE '' END AS TEXT) AS key_author,
        CAST(CASE CAST(sqlc.arg(sort) AS TEXT)
            WHEN 'added' THEN -book_library.id
            WHEN 'recent' THEN -COALESCE(CAST(EXTRACT(EPOCH FROM COALESCE(reading_state.updated_at, playback_state.updated_at)) * 1000000 AS BIGINT), 0)
            WHEN 'series' THEN CASE
                WHEN book_library.series_index > 0 THEN CAST(ROUND(LEAST(book_library.series_index, 1000000000.0) * 10000.0) AS BIGINT)
                ELSE 9223372036854775807
            END
            ELSE 0
        END AS BIGINT) AS key_first,
        CAST(CASE WHEN CAST(sqlc.arg(sort) AS TEXT) = 'recent' THEN -book_library.id ELSE 0 END AS BIGINT) AS key_second,
        CAST(LOWER(book_library.sort_title) AS TEXT) AS key_title
    FROM book_library
    LEFT JOIN reading_state ON book_library.format <> 'audiobook'
        AND reading_state.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        AND reading_state.device_serial = book_library.device_serial
        AND reading_state.rel_path = book_library.rel_path
    LEFT JOIN playback_state ON book_library.format = 'audiobook'
        AND playback_state.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        AND playback_state.device_serial = book_library.device_serial
        AND playback_state.rel_path = book_library.rel_path
        AND (playback_state.watched OR playback_state.position_ms > 0)
    WHERE
        book_library.device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
        AND (
            NOT CAST(sqlc.arg(exclude_audiobooks) AS BOOLEAN)
            OR book_library.format <> 'audiobook'
        )
        AND (
            LOWER(book_library.title) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
            OR LOWER(book_library.authors) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
            OR LOWER(book_library.series) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        )
        AND (
            CAST(sqlc.arg(author) AS TEXT) = ''
            OR EXISTS (
                SELECT 1
                FROM jsonb_array_elements_text(CAST(book_library.authors AS JSONB)) AS a (name)
                WHERE LOWER(a.name) = LOWER(CAST(sqlc.arg(author) AS TEXT))
            )
        )
        AND (
            CAST(sqlc.arg(series) AS TEXT) = ''
            OR LOWER(book_library.series) = LOWER(CAST(sqlc.arg(series) AS TEXT))
        )
        AND (
            CAST(sqlc.arg(format) AS TEXT) = ''
            OR book_library.format = CAST(sqlc.arg(format) AS TEXT)
            OR (CAST(sqlc.arg(format) AS TEXT) = 'comic' AND book_library.format IN ('cbz', 'cbr', 'cb7', 'cbt'))
            OR (CAST(sqlc.arg(format) AS TEXT) = 'kindle' AND book_library.format IN ('mobi', 'azw3'))
        )
        AND CASE CAST(sqlc.arg(status) AS TEXT)
            WHEN 'unread' THEN reading_state.user_id IS NULL AND playback_state.user_id IS NULL
            WHEN 'reading' THEN (reading_state.user_id IS NOT NULL AND NOT reading_state.finished) OR (playback_state.user_id IS NOT NULL AND NOT playback_state.watched)
            WHEN 'finished' THEN COALESCE(reading_state.finished, FALSE) OR COALESCE(playback_state.watched, FALSE)
            ELSE TRUE
        END
) AS listed
WHERE
    (listed.key_author, listed.key_first, listed.key_second, listed.key_title, listed.id) > (
        CAST(sqlc.arg(after_author) AS TEXT), CAST(sqlc.arg(after_first) AS BIGINT),
        CAST(sqlc.arg(after_second) AS BIGINT), CAST(sqlc.arg(after_title) AS TEXT),
        CAST(sqlc.arg(after_id) AS BIGINT)
    )
ORDER BY listed.key_author, listed.key_first, listed.key_second, listed.key_title, listed.id
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- Aggregates for an admin, who can read every book. A caller who cannot
-- aggregates in Go from the books it can read instead (books.ListAuthors and
-- books.ListSeries). "Le Guin" and "le guin" are one author; the name shown
-- is the spelling on the lowest id, the first one indexed, so it does not
-- flicker. The cover is the lowest-id book of the group with a cover, empty
-- when none has one, and cover_version names the picture when it
-- is a chosen one (#5229). serials is a JSON array of the device serials to
-- count.

-- name: ListBookAuthors :many
SELECT
    CAST((array_agg(author.name ORDER BY book_library.id))[1] AS TEXT) AS name,
    CAST(COUNT(*) AS BIGINT) AS book_count,
    CAST(COALESCE((array_agg(book_library.id ORDER BY book_library.id) FILTER (WHERE book_library.cover_kind <> ''))[1], 0) AS BIGINT) AS cover_book_id,
    CAST(COALESCE((array_agg(book_library.device_serial ORDER BY book_library.id) FILTER (WHERE book_library.cover_kind <> ''))[1], '') AS TEXT) AS cover_device_serial,
    CAST(COALESCE((array_agg(book_library.rel_path ORDER BY book_library.id) FILTER (WHERE book_library.cover_kind <> ''))[1], '') AS TEXT) AS cover_rel_path,
    CAST(COALESCE((array_agg(CASE WHEN book_library.cover_kind = 'chosen' THEN book_library.cover_path ELSE '' END ORDER BY book_library.id) FILTER (WHERE book_library.cover_kind <> ''))[1], '') AS TEXT) AS cover_version
FROM book_library
CROSS JOIN LATERAL jsonb_array_elements_text(CAST(book_library.authors AS JSONB)) AS author (name)
WHERE book_library.device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
    AND (NOT CAST(sqlc.arg(exclude_audiobooks) AS BOOLEAN) OR book_library.format <> 'audiobook')
GROUP BY LOWER(author.name)
ORDER BY LOWER(author.name);

-- name: ListBookSeries :many
SELECT
    CAST((array_agg(series ORDER BY id))[1] AS TEXT) AS name,
    CAST(COUNT(*) AS BIGINT) AS book_count,
    CAST(COALESCE((array_agg(id ORDER BY id) FILTER (WHERE cover_kind <> ''))[1], 0) AS BIGINT) AS cover_book_id,
    CAST(COALESCE((array_agg(device_serial ORDER BY id) FILTER (WHERE cover_kind <> ''))[1], '') AS TEXT) AS cover_device_serial,
    CAST(COALESCE((array_agg(rel_path ORDER BY id) FILTER (WHERE cover_kind <> ''))[1], '') AS TEXT) AS cover_rel_path,
    CAST(COALESCE((array_agg(CASE WHEN cover_kind = 'chosen' THEN cover_path ELSE '' END ORDER BY id) FILTER (WHERE cover_kind <> ''))[1], '') AS TEXT) AS cover_version
FROM book_library
WHERE series <> ''
    AND device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
    AND (NOT CAST(sqlc.arg(exclude_audiobooks) AS BOOLEAN) OR format <> 'audiobook')
GROUP BY LOWER(series)
ORDER BY LOWER(series);

-- LockBooksByAuthor is every book by an author, matched without case as
-- ListBookAuthors groups them, locked for a rename (#5230) so a scan of the
-- same book waits. The order keeps two renames from locking each other out.
-- name: LockBooksByAuthor :many
SELECT device_serial, rel_path, authors, author_sort
FROM book_library
WHERE device_serial IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(serials) AS TEXT) AS JSONB)))
    AND EXISTS (
        SELECT 1
        FROM jsonb_array_elements_text(CAST(book_library.authors AS JSONB)) AS author (name)
        WHERE LOWER(author.name) = LOWER(CAST(sqlc.arg(author) AS TEXT))
    )
ORDER BY id
FOR UPDATE OF book_library;

-- SetBookAuthors changes only who a book is by, for a rename and its undo
-- (#5230). It changes no row when the book has left the library.
-- name: SetBookAuthors :execrows
UPDATE book_library
SET authors = sqlc.arg(authors), author_sort = sqlc.arg(author_sort)
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- GetBookCover is where the index found a book's cover (#4888): cover_kind
-- is empty for none, 'package' for a part inside an EPUB, 'sidecar' for Calibre's
-- cover.jpg beside it, 'chosen' for one a person chose, whose cover_path is its
-- version (#5229).
-- name: GetBookCover :one
SELECT cover_kind, cover_path
FROM book_library
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- GetBookDetails is what the About this book sheet shows past the listing
-- (#4896): what the index read from the book, and when the account started
-- and finished it. started_at and finished_at are null for a book it has not
-- opened, finished_at also for one it has not finished.
-- name: GetBookDetails :one
SELECT
    book_library.language,
    book_library.publisher,
    book_library.published,
    book_library.description,
    book_library.page_count,
    reading_state.started_at,
    reading_state.finished_at,
    playback_state.updated_at AS playback_started_at,
    playback_finished.updated_at AS playback_finished_at
FROM book_library
LEFT JOIN reading_state ON book_library.format <> 'audiobook'
    AND reading_state.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND reading_state.device_serial = book_library.device_serial
    AND reading_state.rel_path = book_library.rel_path
LEFT JOIN playback_state ON book_library.format = 'audiobook'
    AND playback_state.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND playback_state.device_serial = book_library.device_serial
    AND playback_state.rel_path = book_library.rel_path
    AND (playback_state.watched OR playback_state.position_ms > 0)
LEFT JOIN playback_state AS playback_finished ON book_library.format = 'audiobook'
    AND playback_finished.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND playback_finished.device_serial = book_library.device_serial
    AND playback_finished.rel_path = book_library.rel_path
    AND playback_finished.watched
WHERE book_library.device_serial = sqlc.arg(device_serial) AND book_library.rel_path = sqlc.arg(rel_path);

-- Book collections (#4894): shelves one account makes for itself. Every
-- query but the move and the delete-under names the account, through the
-- collection's user_id, so no account reads or changes another's.

-- name: CountBookCollections :one
SELECT CAST(COUNT(*) AS BIGINT)
FROM book_collections
WHERE user_id = sqlc.arg(user_id);

-- name: CreateBookCollection :one
INSERT INTO book_collections (user_id, name)
VALUES (sqlc.arg(user_id), sqlc.arg(name))
RETURNING *;

-- name: GetBookCollection :one
SELECT *
FROM book_collections
WHERE id = sqlc.arg(id) AND user_id = sqlc.arg(user_id);

-- name: ListBookCollections :many
SELECT *
FROM book_collections
WHERE user_id = sqlc.arg(user_id)
ORDER BY LOWER(name), id;

-- name: RenameBookCollection :one
UPDATE book_collections
SET name = sqlc.arg(name)
WHERE id = sqlc.arg(id) AND user_id = sqlc.arg(user_id)
RETURNING *;

-- DeleteBookCollection drops a collection and its items, never a book.
-- name: DeleteBookCollection :execrows
DELETE FROM book_collections
WHERE id = sqlc.arg(id) AND user_id = sqlc.arg(user_id);

-- ListBookCollectionEntries is every item of an account's collections whose
-- book is in the library, oldest added first, with whether it has a cover:
-- what the collection list counts and picks a cover from. The caller leaves
-- out the books it cannot read.
-- name: ListBookCollectionEntries :many
SELECT
    book_collection_items.collection_id,
    book_collection_items.device_serial,
    book_collection_items.rel_path,
    book_library.id AS book_id,
    book_library.format,
    book_library.cover_kind,
    book_library.cover_path
FROM book_collection_items
JOIN book_collections ON book_collections.id = book_collection_items.collection_id
JOIN book_library ON book_library.device_serial = book_collection_items.device_serial
    AND book_library.rel_path = book_collection_items.rel_path
WHERE book_collections.user_id = sqlc.arg(user_id)
ORDER BY book_collection_items.collection_id, book_collection_items.added_at,
    book_collection_items.device_serial, book_collection_items.rel_path;

-- ListBookCollectionBooks is a collection's books that are in the library,
-- oldest added first, each with the account's reading_state, as ListBooks
-- answers them. An item whose book is not indexed is left out.
-- name: ListBookCollectionBooks :many
SELECT
    sqlc.embed(book_library),
    CAST(CASE
        WHEN book_library.format = 'audiobook' THEN
            CASE
                WHEN COALESCE(playback_state.watched, FALSE) THEN 1.0
                WHEN COALESCE(playback_state.duration_ms, 0) > 0 THEN LEAST(1.0, GREATEST(0.0, CAST(playback_state.position_ms AS DOUBLE PRECISION) / CAST(playback_state.duration_ms AS DOUBLE PRECISION)))
                ELSE 0.0
            END
        ELSE COALESCE(reading_state.progress, 0)
    END AS DOUBLE PRECISION) AS progress,
    CAST(CASE
        WHEN book_library.format = 'audiobook' THEN COALESCE(playback_state.watched, FALSE)
        ELSE COALESCE(reading_state.finished, FALSE)
    END AS BOOLEAN) AS finished,
    reading_state.updated_at AS last_read,
    playback_state.updated_at AS playback_last_read
FROM book_collection_items
JOIN book_collections ON book_collections.id = book_collection_items.collection_id
JOIN book_library ON book_library.device_serial = book_collection_items.device_serial
    AND book_library.rel_path = book_collection_items.rel_path
LEFT JOIN reading_state ON book_library.format <> 'audiobook'
    AND reading_state.user_id = book_collections.user_id
    AND reading_state.device_serial = book_collection_items.device_serial
    AND reading_state.rel_path = book_collection_items.rel_path
LEFT JOIN playback_state ON book_library.format = 'audiobook'
    AND playback_state.user_id = book_collections.user_id
    AND playback_state.device_serial = book_collection_items.device_serial
    AND playback_state.rel_path = book_collection_items.rel_path
    AND (playback_state.watched OR playback_state.position_ms > 0)
WHERE book_collections.id = sqlc.arg(collection_id) AND book_collections.user_id = sqlc.arg(user_id)
ORDER BY book_collection_items.added_at, book_collection_items.device_serial, book_collection_items.rel_path;

-- CountBookCollectionItems counts every item, books not indexed or not readable
-- included: what the per-collection limit bounds.
-- name: CountBookCollectionItems :one
SELECT CAST(COUNT(*) AS BIGINT)
FROM book_collection_items
WHERE collection_id = sqlc.arg(collection_id);

-- AddBookCollectionItem adds a book; one already in the collection keeps its
-- added_at.
-- name: AddBookCollectionItem :execrows
INSERT INTO book_collection_items (collection_id, device_serial, rel_path)
VALUES (sqlc.arg(collection_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (collection_id, device_serial, rel_path) DO NOTHING;

-- name: RemoveBookCollectionItem :execrows
DELETE FROM book_collection_items
WHERE
    collection_id = sqlc.arg(collection_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- MoveBookCollectionItems points every account's items at a moved book or
-- folder. An item whose collection already holds the destination is skipped;
-- DeleteBookCollectionItemsUnder on the old path clears those leftovers.
-- name: MoveBookCollectionItems :exec
UPDATE book_collection_items
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(book_collection_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    book_collection_items.device_serial = sqlc.arg(old_device_serial)
    AND (
        book_collection_items.rel_path = sqlc.arg(old_rel_path)
        OR substr(book_collection_items.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND NOT EXISTS (
        SELECT 1
        FROM book_collection_items AS held
        WHERE
            held.collection_id = book_collection_items.collection_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(book_collection_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    );

-- DeleteBookCollectionItemsUnder drops every account's items for a deleted
-- book, or for every book under a deleted folder.
-- name: DeleteBookCollectionItemsUnder :exec
DELETE FROM book_collection_items
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

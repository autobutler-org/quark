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
    identifiers, page_count, cover_kind, cover_path, size, mtime,
    scanner_version, indexed_at
) VALUES (
    sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(format), sqlc.arg(title),
    sqlc.arg(sort_title), sqlc.arg(authors), sqlc.arg(author_sort), sqlc.arg(series),
    sqlc.arg(series_index), sqlc.arg(language), sqlc.arg(publisher), sqlc.arg(published),
    sqlc.arg(description), sqlc.arg(identifiers), sqlc.arg(page_count), sqlc.arg(cover_kind),
    sqlc.arg(cover_path), sqlc.arg(size), sqlc.arg(mtime), sqlc.arg(scanner_version),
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
    cover_path = CASE
        WHEN book_library.cover_kind = 'sidecar'
            AND substr(book_library.cover_path, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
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

-- ListBooks is a page of the library, sorted and filtered. sort is 'title',
-- 'author' or 'added' (newest first); every sort ends on the title and then
-- id, so a page boundary is stable. pattern is a lowercased LIKE pattern
-- with '\' escaping (books.LikePattern), matched against the title, the
-- authors and the series; '%' matches every book. format is '' for every
-- format. Access is the caller's to check: a non-admin pages through this in
-- batches and keeps the books it can read.
-- name: ListBooks :many
SELECT *
FROM book_library
WHERE
    (
        LOWER(title) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(authors) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(series) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
    )
    AND (CAST(sqlc.arg(format) AS TEXT) = '' OR format = CAST(sqlc.arg(format) AS TEXT))
ORDER BY
    CASE CAST(sqlc.arg(sort) AS TEXT)
        WHEN 'author' THEN LOWER(author_sort)
        ELSE ''
    END,
    CASE WHEN CAST(sqlc.arg(sort) AS TEXT) = 'added' THEN -id ELSE 0 END,
    LOWER(sort_title),
    id
LIMIT CAST(sqlc.arg('limit') AS BIGINT) OFFSET CAST(sqlc.arg('offset') AS BIGINT);

-- CountBooks counts what ListBooks pages through.
-- name: CountBooks :one
SELECT CAST(COUNT(*) AS BIGINT)
FROM book_library
WHERE
    (
        LOWER(title) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(authors) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(series) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
    )
    AND (CAST(sqlc.arg(format) AS TEXT) = '' OR format = CAST(sqlc.arg(format) AS TEXT));

-- Aggregates for an admin, who can read every book. A caller who cannot
-- aggregates in Go from the books it can read instead. "Le Guin" and
-- "le guin" are one author; the name shown is the spelling on the lowest id,
-- the first one indexed, so it does not flicker. cover_book_id is the lowest id with a cover, 0 when no
-- book of the group has one.

-- name: ListBookAuthors :many
SELECT
    CAST((array_agg(author.name ORDER BY book_library.id))[1] AS TEXT) AS name,
    CAST(COUNT(*) AS BIGINT) AS book_count,
    CAST(COALESCE(MIN(CASE WHEN book_library.cover_kind <> '' THEN book_library.id END), 0) AS BIGINT) AS cover_book_id
FROM book_library
CROSS JOIN LATERAL jsonb_array_elements_text(CAST(book_library.authors AS JSONB)) AS author (name)
GROUP BY LOWER(author.name)
ORDER BY LOWER(author.name);

-- name: ListBookSeries :many
SELECT
    CAST((array_agg(series ORDER BY id))[1] AS TEXT) AS name,
    CAST(COUNT(*) AS BIGINT) AS book_count,
    CAST(COALESCE(MIN(CASE WHEN cover_kind <> '' THEN id END), 0) AS BIGINT) AS cover_book_id
FROM book_library
WHERE series <> ''
GROUP BY LOWER(series)
ORDER BY LOWER(series);

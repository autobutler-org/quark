-- Corrections to a book's title, authors, series (#5228) and cover (#5229). internal/books
-- lays them over what the book says when it writes a book_library row;
-- internal/reading moves them with the book, into the trash and out of it.

-- GetBookEdit leaves out the picture itself, which is large.
-- name: GetBookEdit :one
SELECT title, authors, series, series_index, cover_version
FROM book_edits
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- GetBookEditCover is the picture someone chose, NULL when they chose none.
-- name: GetBookEditCover :one
SELECT cover
FROM book_edits
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- SaveBookEditCover sets or, with NULL, clears the chosen cover, and leaves
-- every other correction as it is.
-- name: SaveBookEditCover :exec
INSERT INTO book_edits (device_serial, rel_path, cover, cover_version, updated_at, updated_by)
VALUES (
    sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(cover), sqlc.narg(cover_version),
    CURRENT_TIMESTAMP, sqlc.narg(updated_by)
)
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    cover         = excluded.cover,
    cover_version = excluded.cover_version,
    updated_at    = excluded.updated_at,
    updated_by    = excluded.updated_by;

-- SaveBookEdit replaces a book's corrected text and leaves its cover. authors is a JSON array, as
-- in book_library; NULL in any column is a field left to the book.
-- name: SaveBookEdit :exec
INSERT INTO book_edits (device_serial, rel_path, title, authors, series, series_index, updated_at, updated_by)
VALUES (
    sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.narg(title), sqlc.narg(authors),
    sqlc.narg(series), sqlc.narg(series_index), CURRENT_TIMESTAMP, sqlc.narg(updated_by)
)
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    title        = excluded.title,
    authors      = excluded.authors,
    series       = excluded.series,
    series_index = excluded.series_index,
    updated_at   = excluded.updated_at,
    updated_by   = excluded.updated_by;

-- DeleteBookEdit drops one book's correction, nothing under it.
-- name: DeleteBookEdit :exec
DELETE FROM book_edits
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- DeleteBookEditsUnder drops the correction of the book at rel_path, and of
-- every book under it when rel_path is a folder.
-- name: DeleteBookEditsUnder :exec
DELETE FROM book_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveBookEdits points the corrections of a moved book or folder at its new
-- path. The caller clears the destination with DeleteBookEditsUnder first, so
-- no moved row collides with one already there.
-- name: MoveBookEdits :exec
UPDATE book_edits
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(book_edits.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    book_edits.device_serial = sqlc.arg(old_device_serial)
    AND (
        book_edits.rel_path = sqlc.arg(old_rel_path)
        OR substr(book_edits.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

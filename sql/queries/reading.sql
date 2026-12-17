-- Queries behind internal/reading: each account's place in each book (#4847).
--
-- No row is an unread book, a row with finished false a book being read, and
-- a row with finished true a finished one. The books listing joins
-- reading_state on (user_id, device_serial, rel_path) for that status and
-- orders its recent sort by updated_at.

-- name: GetReadingState :one
SELECT
    *
FROM
    reading_state
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- SaveReadingPlace stores where an account is in a book. finished is sticky:
-- a save with it false keeps a finished book finished, and finished_at keeps
-- the first time it was finished. started_at is the first save's.
-- name: SaveReadingPlace :one
INSERT INTO
    reading_state (user_id, device_serial, rel_path, locator, progress, finished, device_name, started_at, finished_at, updated_at)
VALUES
    (
        sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(locator), sqlc.arg(progress),
        sqlc.arg(finished), sqlc.arg(device_name), sqlc.arg(now),
        CASE WHEN CAST(sqlc.arg(finished) AS BOOLEAN) THEN CAST(sqlc.arg(now) AS TIMESTAMPTZ) END,
        sqlc.arg(now)
    )
ON CONFLICT (user_id, device_serial, rel_path) DO UPDATE SET
    locator = excluded.locator,
    progress = excluded.progress,
    finished = reading_state.finished OR excluded.finished,
    device_name = excluded.device_name,
    finished_at = COALESCE(reading_state.finished_at, excluded.finished_at),
    updated_at = excluded.updated_at
RETURNING
    *;

-- MarkReadingFinished marks a book finished by hand, keeping the stored place.
-- name: MarkReadingFinished :one
INSERT INTO
    reading_state (user_id, device_serial, rel_path, progress, finished, device_name, started_at, finished_at, updated_at)
VALUES
    (sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), 1, TRUE, sqlc.arg(device_name), sqlc.arg(now), sqlc.arg(now), sqlc.arg(now))
ON CONFLICT (user_id, device_serial, rel_path) DO UPDATE SET
    progress = 1,
    finished = TRUE,
    device_name = excluded.device_name,
    finished_at = COALESCE(reading_state.finished_at, excluded.finished_at),
    updated_at = excluded.updated_at
RETURNING
    *;

-- DeleteReadingState forgets an account's place in a book: marking it unread.
-- name: DeleteReadingState :exec
DELETE FROM reading_state
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- ListRecentReading returns an account's started, unfinished books, the most
-- recently read first.
-- name: ListRecentReading :many
SELECT
    *
FROM
    reading_state
WHERE
    user_id = sqlc.arg(user_id)
    AND NOT finished
ORDER BY
    updated_at DESC,
    device_serial,
    rel_path
LIMIT sqlc.arg('limit');

-- DeleteReadingStateUnder drops every account's place in a deleted book, and
-- in every book under a deleted folder. Matched with substr rather than LIKE,
-- so a '%' or '_' in a name is not a wildcard.
-- name: DeleteReadingStateUnder :exec
DELETE FROM reading_state
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveReadingState points every account's places at a moved book or folder.
-- A row whose account already has a place at the destination is skipped;
-- DeleteReadingStateUnder on the old path clears those leftovers.
-- name: MoveReadingState :exec
UPDATE reading_state
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(reading_state.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    reading_state.device_serial = sqlc.arg(old_device_serial)
    AND (
        reading_state.rel_path = sqlc.arg(old_rel_path)
        OR substr(reading_state.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND NOT EXISTS (
        SELECT
            1
        FROM
            reading_state AS held
        WHERE
            held.user_id = reading_state.user_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(reading_state.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    );

-- Book annotations (#4868): each account's bookmarks and highlights, a note
-- optionally on either. Every query but the move and delete-under names the
-- account, so no account reads or writes another's marks.

-- name: ListBookAnnotations :many
SELECT
    *
FROM
    book_annotations
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
ORDER BY
    progress,
    created_at,
    id;

-- GetBookAnnotationOwner reads who holds an id and on which book, whatever
-- the account, so an upsert can tell a new id from one already in use.
-- name: GetBookAnnotationOwner :one
SELECT
    user_id,
    device_serial,
    rel_path
FROM
    book_annotations
WHERE
    id = sqlc.arg(id);

-- name: CountBookAnnotations :one
SELECT
    COUNT(*)
FROM
    book_annotations
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- UpsertBookAnnotation creates a mark or replaces one of the same account's
-- on the same book. An id held by another account or on another book is left
-- alone and returns no row.
-- name: UpsertBookAnnotation :one
INSERT INTO
    book_annotations (
        id, user_id, device_serial, rel_path, kind, start_locator, end_locator, progress, excerpt, note, color,
        created_at, updated_at
    )
VALUES
    (
        sqlc.arg(id), sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(kind),
        sqlc.arg(start_locator), sqlc.arg(end_locator), sqlc.arg(progress), sqlc.arg(excerpt), sqlc.arg(note),
        sqlc.arg(color), sqlc.arg(now), sqlc.arg(now)
    )
ON CONFLICT (id) DO UPDATE SET
    kind = excluded.kind,
    start_locator = excluded.start_locator,
    end_locator = excluded.end_locator,
    progress = excluded.progress,
    excerpt = excluded.excerpt,
    note = excluded.note,
    color = excluded.color,
    updated_at = excluded.updated_at
WHERE
    book_annotations.user_id = excluded.user_id
    AND book_annotations.device_serial = excluded.device_serial
    AND book_annotations.rel_path = excluded.rel_path
RETURNING
    *;

-- name: DeleteBookAnnotation :execrows
DELETE FROM book_annotations
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id);

-- DeleteBookAnnotationsUnder drops every account's marks in a deleted book,
-- and in every book under a deleted folder, matched like
-- DeleteReadingStateUnder.
-- name: DeleteBookAnnotationsUnder :exec
DELETE FROM book_annotations
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveBookAnnotations points every account's marks at a moved book or
-- folder. Marks are keyed by id, so none collides at the destination.
-- name: MoveBookAnnotations :exec
UPDATE book_annotations
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(book_annotations.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    book_annotations.device_serial = sqlc.arg(old_device_serial)
    AND (
        book_annotations.rel_path = sqlc.arg(old_rel_path)
        OR substr(book_annotations.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

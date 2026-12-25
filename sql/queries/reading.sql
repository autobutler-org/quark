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

-- SaveReadingPlaceIfNewer is SaveReadingPlace with last-write-wins conflict
-- protection for offline reading-position sync (#4920): an update whose
-- timestamp is strictly older than the stored updated_at is ignored and
-- returns no row so the caller can return the winning state.
-- name: SaveReadingPlaceIfNewer :one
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
WHERE
    reading_state.updated_at <= excluded.updated_at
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

-- ListMarkedBooks counts an account's marks in each book it has marked
-- (#5454), the book marked most recently first. notes counts the marks that
-- carry a note, bookmarks and highlights alike. The title is the library's,
-- empty for a book it has not indexed.
-- name: ListMarkedBooks :many
SELECT
    ba.device_serial,
    ba.rel_path,
    CAST(COUNT(*) FILTER (WHERE ba.kind = 'bookmark') AS BIGINT) AS bookmarks,
    CAST(COUNT(*) FILTER (WHERE ba.kind = 'highlight') AS BIGINT) AS highlights,
    CAST(COUNT(*) FILTER (WHERE ba.note <> '') AS BIGINT) AS notes,
    CAST(MAX(ba.updated_at) AS TIMESTAMPTZ) AS last_marked_at,
    CAST(COALESCE(MAX(bl.title), '') AS TEXT) AS title
FROM
    book_annotations AS ba
    LEFT JOIN book_library AS bl ON bl.device_serial = ba.device_serial
    AND bl.rel_path = ba.rel_path
WHERE
    ba.user_id = sqlc.arg(user_id)
GROUP BY
    ba.device_serial,
    ba.rel_path
ORDER BY
    last_marked_at DESC,
    ba.device_serial,
    ba.rel_path
LIMIT sqlc.arg('limit');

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

-- Reading days (#4917): each account's daily reading seconds per book. Every
-- query except move and archive-under names the account, so no account sees or
-- changes another's history.

-- LockReadingDay serializes concurrent increments for one account's day so the
-- per-day 24-hour cap cannot be exceeded by racing requests.
-- name: LockReadingDay :exec
SELECT pg_advisory_xact_lock(
    hashtext('reading_days:' || CAST(CAST(sqlc.arg(user_id) AS BIGINT) AS TEXT)),
    hashtext(CAST(sqlc.arg(day) AS TEXT))
);

-- GetReadingDayTotal returns the account's total seconds across all books
-- (active and deleted) on one local day.
-- name: GetReadingDayTotal :one
SELECT CAST(COALESCE(SUM(seconds), 0) AS BIGINT) AS seconds
FROM reading_days
WHERE
    user_id = sqlc.arg(user_id)
    AND day = sqlc.arg(day);

-- GetActiveReadingDayBook returns an account's active row for a book on one
-- local day.
-- name: GetActiveReadingDayBook :one
SELECT *
FROM reading_days
WHERE
    user_id = sqlc.arg(user_id)
    AND day = sqlc.arg(day)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND NOT deleted;

-- GetBookTitleForReading reads the indexed book title when book_library has one.
-- name: GetBookTitleForReading :one
SELECT title
FROM book_library
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- AddReadingDaySeconds adds clamped seconds to an account's active row for a
-- book on a local day, keeping an explicit or library title over a filename
-- fallback.
-- name: AddReadingDaySeconds :one
INSERT INTO reading_days (user_id, day, device_serial, rel_path, title, seconds)
VALUES (
    sqlc.arg(user_id),
    sqlc.arg(day),
    sqlc.arg(device_serial),
    sqlc.arg(rel_path),
    COALESCE(NULLIF(CAST(sqlc.arg(title) AS TEXT), ''), CAST(sqlc.arg(fallback_title) AS TEXT)),
    sqlc.arg(seconds)
)
ON CONFLICT (user_id, day, device_serial, rel_path) WHERE NOT deleted DO UPDATE SET
    seconds = reading_days.seconds + excluded.seconds,
    title = CASE
        WHEN CAST(sqlc.arg(title) AS TEXT) <> '' THEN CAST(sqlc.arg(title) AS TEXT)
        WHEN reading_days.title <> '' THEN reading_days.title
        ELSE CAST(sqlc.arg(fallback_title) AS TEXT)
    END
RETURNING *;

-- ListReadingDayTotals returns an account's total seconds per local day within
-- an inclusive YYYY-MM-DD range, including seconds from deleted books.
-- name: ListReadingDayTotals :many
SELECT
    day,
    CAST(SUM(seconds) AS BIGINT) AS seconds
FROM reading_days
WHERE
    user_id = sqlc.arg(user_id)
    AND day >= sqlc.arg(from_day)
    AND day <= sqlc.arg(to_day)
    AND seconds > 0
GROUP BY day
ORDER BY day ASC;

-- ListReadingBookTotals returns an account's total seconds per book within an
-- inclusive YYYY-MM-DD range. Active rows group by (device_serial, rel_path)
-- and prefer book_library.title when available; deleted rows group by their
-- preserved title with empty device_serial and rel_path.
-- name: ListReadingBookTotals :many
WITH grouped AS (
    SELECT
        rd.deleted,
        rd.device_serial,
        rd.rel_path,
        CASE WHEN rd.deleted THEN rd.title ELSE '' END AS deleted_title,
        CAST(COALESCE(NULLIF(MAX(bl.title), ''), NULLIF(MAX(rd.title), ''), '') AS TEXT) AS live_title,
        CAST(SUM(rd.seconds) AS BIGINT) AS seconds
    FROM reading_days AS rd
    LEFT JOIN book_library AS bl
        ON NOT rd.deleted
        AND bl.device_serial = rd.device_serial
        AND bl.rel_path = rd.rel_path
    WHERE
        rd.user_id = sqlc.arg(user_id)
        AND rd.day >= sqlc.arg(from_day)
        AND rd.day <= sqlc.arg(to_day)
        AND rd.seconds > 0
    GROUP BY
        rd.deleted,
        rd.device_serial,
        rd.rel_path,
        CASE WHEN rd.deleted THEN rd.title ELSE '' END
)
SELECT
    deleted,
    device_serial,
    rel_path,
    CAST(CASE WHEN deleted THEN deleted_title ELSE live_title END AS TEXT) AS title,
    seconds
FROM grouped
ORDER BY
    seconds DESC,
    LOWER(CASE WHEN deleted THEN deleted_title ELSE live_title END) ASC,
    deleted ASC,
    device_serial ASC,
    rel_path ASC;

-- ListAllReadingDays returns every local YYYY-MM-DD day on which an account
-- recorded any positive reading time, ascending, for streak calculations.
-- name: ListAllReadingDays :many
SELECT day
FROM reading_days
WHERE user_id = sqlc.arg(user_id)
GROUP BY day
HAVING SUM(seconds) > 0
ORDER BY day ASC;

-- ListFinishedBooksInRange returns the books an account finished within
-- [from_time, to_time_exclusive), most recently finished first.
-- name: ListFinishedBooksInRange :many
SELECT
    rs.device_serial,
    rs.rel_path,
    rs.finished_at,
    CAST(COALESCE(bl.title, '') AS TEXT) AS title
FROM reading_state AS rs
LEFT JOIN book_library AS bl
    ON bl.device_serial = rs.device_serial
    AND bl.rel_path = rs.rel_path
WHERE
    rs.user_id = sqlc.arg(user_id)
    AND rs.finished
    AND rs.finished_at IS NOT NULL
    AND rs.finished_at >= sqlc.arg(from_time)
    AND rs.finished_at < sqlc.arg(to_time_exclusive)
ORDER BY
    rs.finished_at DESC,
    rs.device_serial ASC,
    rs.rel_path ASC;

-- DeleteUserReadingDays clears all reading time rows for one account.
-- name: DeleteUserReadingDays :exec
DELETE FROM reading_days
WHERE user_id = sqlc.arg(user_id);

-- ArchiveReadingDaysUnder keeps every account's past reading seconds for a
-- deleted book, or every book under a deleted folder, under the book's last
-- known title so past totals never shrink and a new file placed at the same
-- path starts fresh. Matched with substr rather than LIKE, so '%' or '_' in a
-- name is not a wildcard.
-- name: ArchiveReadingDaysUnder :exec
UPDATE reading_days
SET
    title = COALESCE(
        NULLIF(
            (
                SELECT bl.title
                FROM book_library AS bl
                WHERE bl.device_serial = reading_days.device_serial
                  AND bl.rel_path = reading_days.rel_path
            ),
            ''
        ),
        NULLIF(reading_days.title, ''),
        NULLIF(regexp_replace(regexp_replace(reading_days.rel_path, '^.*/', ''), '\.[^./]+$', ''), ''),
        regexp_replace(reading_days.rel_path, '^.*/', '')
    ),
    device_serial = '',
    rel_path = '',
    deleted = TRUE
WHERE
    NOT reading_days.deleted
    AND reading_days.device_serial = sqlc.arg(device_serial)
    AND (
        reading_days.rel_path = sqlc.arg(rel_path)
        OR substr(reading_days.rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveReadingDays points every account's active reading days at a moved book
-- or folder, updating title from book_library or the new file name when the
-- stored title came from the old file name. Callers archive any active rows at
-- the destination first so overwriting a book never collides on the active
-- unique index.
-- name: MoveReadingDays :exec
UPDATE reading_days
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(reading_days.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1),
    title = COALESCE(
        NULLIF(
            (
                SELECT bl.title
                FROM book_library AS bl
                WHERE bl.device_serial = sqlc.arg(new_device_serial)
                  AND bl.rel_path = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(reading_days.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
            ),
            ''
        ),
        NULLIF(
            (
                SELECT bl.title
                FROM book_library AS bl
                WHERE bl.device_serial = reading_days.device_serial
                  AND bl.rel_path = reading_days.rel_path
            ),
            ''
        ),
        CASE
            WHEN reading_days.title = ''
                OR reading_days.title = COALESCE(
                    NULLIF(regexp_replace(regexp_replace(reading_days.rel_path, '^.*/', ''), '\.[^./]+$', ''), ''),
                    regexp_replace(reading_days.rel_path, '^.*/', '')
                )
            THEN COALESCE(
                NULLIF(
                    regexp_replace(
                        regexp_replace(
                            CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(reading_days.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1),
                            '^.*/',
                            ''
                        ),
                        '\.[^./]+$',
                        ''
                    ),
                    ''
                ),
                regexp_replace(
                    CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(reading_days.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1),
                    '^.*/',
                    ''
                )
            )
            ELSE reading_days.title
        END
    )
WHERE
    NOT reading_days.deleted
    AND reading_days.device_serial = sqlc.arg(old_device_serial)
    AND (
        reading_days.rel_path = CAST(sqlc.arg(old_rel_path) AS TEXT)
        OR substr(reading_days.rel_path, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
    );

-- KOReader Progress sync companion state (#4922): holds KOReader's raw
-- XPointer, raw device string, and device_id beside reading_state so
-- KOReader-to-KOReader sync stays lossless and close-echo pushes never degrade
-- an exact Quark BookLocator. Cleared whenever Quark writes a new place.

-- name: GetKOReaderSyncState :one
SELECT *
FROM koreader_sync_state
WHERE user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: UpsertKOReaderSyncState :one
INSERT INTO koreader_sync_state (
    user_id, device_serial, rel_path, xpointer, raw_device, device_id, updated_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(device_serial),
    sqlc.arg(rel_path),
    sqlc.arg(xpointer),
    sqlc.arg(raw_device),
    sqlc.arg(device_id),
    sqlc.arg(now)
)
ON CONFLICT (user_id, device_serial, rel_path) DO UPDATE SET
    xpointer = excluded.xpointer,
    raw_device = excluded.raw_device,
    device_id = excluded.device_id,
    updated_at = excluded.updated_at
RETURNING *;

-- name: DeleteKOReaderSyncState :exec
DELETE FROM koreader_sync_state
WHERE user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: DeleteKOReaderSyncStateUnder :exec
DELETE FROM koreader_sync_state
WHERE device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- name: MoveKOReaderSyncState :exec
UPDATE koreader_sync_state
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(koreader_sync_state.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    koreader_sync_state.device_serial = sqlc.arg(old_device_serial)
    AND (
        koreader_sync_state.rel_path = sqlc.arg(old_rel_path)
        OR substr(koreader_sync_state.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND NOT EXISTS (
        SELECT 1
        FROM koreader_sync_state AS held
        WHERE held.user_id = koreader_sync_state.user_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(koreader_sync_state.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    );

-- Capped per-user fallback store for sideloaded books not indexed in
-- book_library (#4922 Option U1). Strictly scoped by user_id.

-- name: GetKOReaderUnmatchedProgress :one
SELECT *
FROM koreader_unmatched_progress
WHERE user_id = sqlc.arg(user_id)
    AND document = sqlc.arg(document);

-- name: UpsertKOReaderUnmatchedProgress :one
INSERT INTO koreader_unmatched_progress (
    user_id, document, progress, percentage, device, device_id, updated_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(document),
    sqlc.arg(progress),
    sqlc.arg(percentage),
    sqlc.arg(device),
    sqlc.arg(device_id),
    sqlc.arg(now)
)
ON CONFLICT (user_id, document) DO UPDATE SET
    progress = excluded.progress,
    percentage = excluded.percentage,
    device = excluded.device,
    device_id = excluded.device_id,
    updated_at = excluded.updated_at
RETURNING *;

-- name: DeleteKOReaderUnmatchedProgress :exec
DELETE FROM koreader_unmatched_progress
WHERE user_id = sqlc.arg(user_id)
    AND document = sqlc.arg(document);

-- name: PruneKOReaderUnmatchedProgress :exec
DELETE FROM koreader_unmatched_progress
WHERE koreader_unmatched_progress.user_id = sqlc.arg(user_id)
    AND koreader_unmatched_progress.document IN (
        SELECT stale.document
        FROM koreader_unmatched_progress AS stale
        WHERE stale.user_id = sqlc.arg(user_id)
        ORDER BY stale.updated_at DESC, stale.document DESC
        OFFSET CAST(sqlc.arg(keep_limit) AS BIGINT)
    );

-- Queries behind internal/playback: per-user video resume position and watched flag.

-- name: GetPlaybackState :one
SELECT
    user_id,
    device_serial,
    rel_path,
    position_ms,
    duration_ms,
    watched,
    updated_at
FROM
    playback_state
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: UpsertPlaybackState :exec
INSERT INTO
    playback_state (user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at)
VALUES
    (sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(position_ms), sqlc.arg(duration_ms), sqlc.arg(watched), sqlc.arg(updated_at))
ON CONFLICT (user_id, device_serial, rel_path) DO UPDATE SET
    position_ms = excluded.position_ms,
    duration_ms = excluded.duration_ms,
    watched = excluded.watched,
    updated_at = excluded.updated_at;

-- name: DeletePlaybackState :exec
DELETE FROM playback_state
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- ListInProgressPlayback returns an account's started, unwatched videos, the
-- most recently played first, for the "Continue watching" row (#2985).
-- name: ListInProgressPlayback :many
SELECT
    user_id,
    device_serial,
    rel_path,
    position_ms,
    duration_ms,
    watched,
    updated_at
FROM
    playback_state
WHERE
    user_id = sqlc.arg(user_id)
    AND NOT watched
    AND position_ms > 0
ORDER BY
    updated_at DESC,
    device_serial,
    rel_path
LIMIT sqlc.arg('limit');

-- ListPlaybackStates returns every video an account has state for, so the
-- theater library (#4709) can mark each tile watched or in progress with one
-- query rather than one per tile.
-- name: ListPlaybackStates :many
SELECT
    user_id,
    device_serial,
    rel_path,
    position_ms,
    duration_ms,
    watched,
    updated_at
FROM
    playback_state
WHERE
    user_id = sqlc.arg(user_id);

-- ListPlaybackBookmarks returns an account's bookmarks in one file, in the
-- order they come in the file (#4931).
-- name: ListPlaybackBookmarks :many
SELECT
    id,
    user_id,
    device_serial,
    rel_path,
    position_ms,
    note,
    created_at
FROM
    playback_bookmarks
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
ORDER BY
    position_ms,
    id;

-- CountPlaybackBookmarks is how many bookmarks an account has in one file,
-- which is capped.
-- name: CountPlaybackBookmarks :one
SELECT
    COUNT(*)
FROM
    playback_bookmarks
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: CreatePlaybackBookmark :one
INSERT INTO
    playback_bookmarks (user_id, device_serial, rel_path, position_ms, note, created_at)
VALUES
    (sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(position_ms), sqlc.arg(note), sqlc.arg(created_at))
RETURNING
    id,
    user_id,
    device_serial,
    rel_path,
    position_ms,
    note,
    created_at;

-- DeletePlaybackBookmark removes one of an account's own bookmarks; another
-- account's id deletes nothing.
-- name: DeletePlaybackBookmark :execrows
DELETE FROM playback_bookmarks
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id);

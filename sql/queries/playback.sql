-- Queries behind pkg/util/playbackutil: per-user video resume position and watched flag.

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

-- photo_overrides holds what a person corrected about a photo without
-- touching its file (#4174). Anything that reads a capture date reads the
-- override first: photoutil.TakenDates is where the two meet.

-- name: GetPhotoDateOverride :one
SELECT taken_at, taken_offset_minutes
FROM photo_overrides
WHERE device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND taken_at IS NOT NULL;

-- ListPhotoDateOverrides returns every corrected capture date, for the
-- date-taken sort and everything else that orders or groups by it.
-- name: ListPhotoDateOverrides :many
SELECT device_serial, rel_path, taken_at
FROM photo_overrides
WHERE taken_at IS NOT NULL;

-- name: UpsertPhotoDateOverride :exec
INSERT INTO photo_overrides (device_serial, rel_path, taken_at, taken_offset_minutes, updated_at)
VALUES (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(taken_at), sqlc.arg(taken_offset_minutes), strftime('%Y-%m-%d %H:%M:%f', 'now'))
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    taken_at = excluded.taken_at,
    taken_offset_minutes = excluded.taken_offset_minutes,
    updated_at = excluded.updated_at;

-- DeletePhotoDateOverride is Revert to original. The date is the only thing
-- the table holds today, so it drops the row; a later column makes this clear
-- only the date columns.
-- name: DeletePhotoDateOverride :exec
DELETE FROM photo_overrides
WHERE device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- DeletePhotoOverridesUnder drops the overrides of a deleted path, and of
-- every photo under it when the path is a folder.
-- name: DeletePhotoOverridesUnder :exec
DELETE FROM photo_overrides
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoOverrides points the overrides of a moved file or folder at its
-- new path. The caller clears the destination with DeletePhotoOverridesUnder
-- first, so no moved row collides with one already there.
-- name: MovePhotoOverrides :exec
UPDATE photo_overrides
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_overrides.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_overrides.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_overrides.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_overrides.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

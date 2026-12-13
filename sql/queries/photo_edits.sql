-- GetPhotoLocationEdit reads one photo's location edit, when it has one:
-- location_state 'set' with a position, or 'removed' (#4175).
-- name: GetPhotoLocationEdit :one
SELECT
    CAST(location_state AS TEXT) AS location_state,
    latitude,
    longitude,
    updated_by
FROM
    photo_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND location_state IS NOT NULL
LIMIT
    1;

-- ListPhotoLocationEdits returns every location edit, for the Locations view
-- to lay over the positions read from EXIF.
-- name: ListPhotoLocationEdits :many
SELECT
    device_serial,
    rel_path,
    CAST(location_state AS TEXT) AS location_state,
    latitude,
    longitude
FROM
    photo_edits
WHERE
    location_state IS NOT NULL;

-- SetPhotoLocationEdit records a photo's location edit: 'set' with a
-- position, or 'removed' with NULL and NULL.
-- name: SetPhotoLocationEdit :exec
INSERT INTO
    photo_edits (device_serial, rel_path, location_state, latitude, longitude, updated_at, updated_by)
VALUES
    (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(location_state), sqlc.arg(latitude), sqlc.arg(longitude), strftime('%Y-%m-%d %H:%M:%f', 'now'), sqlc.arg(updated_by))
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    location_state = excluded.location_state,
    latitude = excluded.latitude,
    longitude = excluded.longitude,
    updated_at = excluded.updated_at,
    updated_by = excluded.updated_by;

-- RevertPhotoLocationEdit drops a photo's location edit, so the location in
-- its EXIF applies again. It clears only the location columns; the caller
-- then runs DeleteEmptyPhotoEdit for a row left with no edit.
-- name: RevertPhotoLocationEdit :exec
UPDATE photo_edits
SET
    location_state = NULL,
    latitude = NULL,
    longitude = NULL,
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now'),
    updated_by = sqlc.arg(updated_by)
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- GetPhotoDateEdit reads one photo's corrected capture date and its time
-- zone, when it has one (#4174).
-- name: GetPhotoDateEdit :one
SELECT
    taken_at,
    taken_offset_minutes
FROM
    photo_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND taken_at IS NOT NULL
LIMIT
    1;

-- ListPhotoDateEdits returns every corrected capture date, for the
-- date-taken sort and everything else that orders or groups by it.
-- name: ListPhotoDateEdits :many
SELECT
    device_serial,
    rel_path,
    taken_at
FROM
    photo_edits
WHERE
    taken_at IS NOT NULL;

-- SetPhotoDateEdit records a photo's corrected capture date and time zone,
-- leaving a location edit on the same row as it is.
-- name: SetPhotoDateEdit :exec
INSERT INTO
    photo_edits (device_serial, rel_path, taken_at, taken_offset_minutes, updated_at, updated_by)
VALUES
    (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(taken_at), sqlc.arg(taken_offset_minutes), strftime('%Y-%m-%d %H:%M:%f', 'now'), sqlc.arg(updated_by))
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    taken_at = excluded.taken_at,
    taken_offset_minutes = excluded.taken_offset_minutes,
    updated_at = excluded.updated_at,
    updated_by = excluded.updated_by;

-- RevertPhotoDateEdit drops a photo's date edit, so the camera's date applies
-- again. It clears only the date columns; the caller then runs
-- DeleteEmptyPhotoEdit for a row left with no edit.
-- name: RevertPhotoDateEdit :exec
UPDATE photo_edits
SET
    taken_at = NULL,
    taken_offset_minutes = NULL,
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now'),
    updated_by = sqlc.arg(updated_by)
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- DeleteEmptyPhotoEdit deletes a photo's row once it holds no edit, after a
-- revert cleared the last one.
-- name: DeleteEmptyPhotoEdit :exec
DELETE FROM photo_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND location_state IS NULL
    AND taken_at IS NULL;

-- DeletePhotoEditsUnder drops the edits of a deleted path, and of every photo
-- under it when the path is a folder.
-- name: DeletePhotoEditsUnder :exec
DELETE FROM photo_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoEdits points the edits of a moved file or folder at its new path.
-- The caller clears the destination with DeletePhotoEditsUnder first, so no
-- moved row collides with one already there.
-- name: MovePhotoEdits :exec
UPDATE photo_edits
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_edits.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_edits.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_edits.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_edits.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

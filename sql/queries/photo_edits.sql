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
-- its EXIF applies again. Location is the only edit a row holds yet, so the
-- row goes; once the date edit (#4174) joins, this clears the location
-- columns and deletes only a row left with no edit.
-- name: RevertPhotoLocationEdit :exec
DELETE FROM photo_edits
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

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

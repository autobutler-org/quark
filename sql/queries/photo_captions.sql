-- Photo captions (#4176). A caption belongs to the photo, so no query names
-- an account; the caller has checked the photo's access.
-- name: GetPhotoCaption :one
SELECT
    caption
FROM
    photo_captions
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: UpsertPhotoCaption :exec
INSERT INTO
    photo_captions (device_serial, rel_path, caption, updated_at)
VALUES
    (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(caption), strftime('%Y-%m-%d %H:%M:%f', 'now'))
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    caption = excluded.caption,
    updated_at = excluded.updated_at;

-- name: DeletePhotoCaption :exec
DELETE FROM photo_captions
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- DeletePhotoCaptionsUnder drops the caption of a deleted path, and of every
-- photo under it when the path is a folder.
-- name: DeletePhotoCaptionsUnder :exec
DELETE FROM photo_captions
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoCaptions points the captions of a moved file or folder at its new
-- path. The caller clears the destination with DeletePhotoCaptionsUnder
-- first, so no moved row collides with one already there.
-- name: MovePhotoCaptions :exec
UPDATE photo_captions
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_captions.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_captions.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_captions.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_captions.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

-- ListPhotoCaptionTexts is the caption every photo shows: the typed one, or
-- the one its file carries when nobody has typed one. Search matches it in
-- Go, so case folds the same way on both engines and for every alphabet. The
-- caller checks access to each path, so no order is promised.
-- name: ListPhotoCaptionTexts :many
SELECT
    device_serial,
    rel_path,
    caption
FROM
    photo_captions
UNION ALL
SELECT
    photo_hashes.device_serial,
    photo_hashes.rel_path,
    CAST(photo_hashes.embedded_caption AS TEXT) AS caption
FROM
    photo_hashes
WHERE
    photo_hashes.embedded_caption IS NOT NULL
    AND photo_hashes.embedded_caption <> ''
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_captions AS typed
        WHERE
            typed.device_serial = photo_hashes.device_serial
            AND typed.rel_path = photo_hashes.rel_path
    ) = 0;

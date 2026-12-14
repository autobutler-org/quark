-- GetPhotoKeyFrame reads the key photo an account sees for a Live Photo
-- (#4159): its own choice when it made one, or else the shared one. The
-- image itself is read by GetPhotoKeyFrameImage, only when a thumbnail is cut.
-- The caller's own row sorts first through the mine column: sqlc leaves a
-- parameter in an ORDER BY expression unexpanded.
-- name: GetPhotoKeyFrame :one
SELECT
    id,
    user_id,
    offset_ms,
    shared,
    version,
    CAST(image IS NOT NULL AS BOOLEAN) AS has_image,
    CAST(
        CASE
            WHEN user_id = sqlc.arg(user_id) THEN 1
            ELSE 0
        END AS BIGINT
    ) AS mine
FROM
    photo_key_frames
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND (
        user_id = sqlc.arg(user_id)
        OR shared = TRUE
    )
ORDER BY
    mine DESC,
    updated_at DESC,
    id DESC
LIMIT
    1;

-- name: GetPhotoKeyFrameImage :one
SELECT
    image
FROM
    photo_key_frames
WHERE
    id = sqlc.arg(id);

-- UpsertPhotoKeyFrame records an account's choice for a photo, replacing the
-- one it made before.
-- name: UpsertPhotoKeyFrame :exec
INSERT INTO
    photo_key_frames (user_id, device_serial, rel_path, offset_ms, shared, version, image, updated_at)
VALUES
    (
        sqlc.arg(user_id),
        sqlc.arg(device_serial),
        sqlc.arg(rel_path),
        sqlc.arg(offset_ms),
        sqlc.arg(shared),
        sqlc.arg(version),
        sqlc.arg(image),
        strftime('%Y-%m-%d %H:%M:%f', 'now')
    )
ON CONFLICT (user_id, device_serial, rel_path) DO UPDATE SET
    offset_ms = excluded.offset_ms,
    shared = excluded.shared,
    version = excluded.version,
    image = excluded.image,
    updated_at = excluded.updated_at;

-- DeleteSharedPhotoKeyFrames drops the shared choice for a photo, so the one
-- a writer makes next is the only one.
-- name: DeleteSharedPhotoKeyFrames :exec
DELETE FROM photo_key_frames
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND shared = TRUE;

-- name: DeletePhotoKeyFrame :exec
DELETE FROM photo_key_frames
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- DeletePhotoKeyFramesUnder drops every account's key photo of a deleted
-- path, and of every photo under it when the path is a folder.
-- name: DeletePhotoKeyFramesUnder :exec
DELETE FROM photo_key_frames
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoKeyFrames points the key photos of a moved file or folder at its
-- new path. The caller clears the destination with DeletePhotoKeyFramesUnder
-- first, so no moved row collides with one already there.
-- name: MovePhotoKeyFrames :exec
UPDATE photo_key_frames
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_key_frames.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_key_frames.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_key_frames.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_key_frames.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

-- Each account's archive and private collection (#3499). A row only ever
-- changes the view of the account that wrote it.

-- name: MarkPhotoVisibility :exec
INSERT INTO
    photo_visibility (user_id, device_serial, rel_path, state)
VALUES
    (sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(state))
ON CONFLICT (user_id, device_serial, rel_path, state) DO NOTHING;

-- name: UnmarkPhotoVisibility :exec
DELETE FROM photo_visibility
WHERE
    user_id = sqlc.arg(user_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
    AND state = sqlc.arg(state);

-- name: ListPhotoVisibility :many
SELECT
    device_serial,
    rel_path,
    state
FROM
    photo_visibility
WHERE
    user_id = sqlc.arg(user_id);

-- DeletePhotoVisibilityUnder drops the marks on a path that is gone for good,
-- and every mark under it when the path is a folder, for every account.
-- name: DeletePhotoVisibilityUnder :exec
DELETE FROM photo_visibility
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoVisibility points the marks on a moved file or folder at its new
-- path, for every account, as MoveFavorites does. The count guard skips a
-- mark the account already holds at the destination; DeletePhotoVisibilityUnder
-- on the old path clears those leftovers.
-- name: MovePhotoVisibility :exec
UPDATE photo_visibility
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_visibility.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_visibility.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_visibility.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_visibility.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_visibility AS held
        WHERE
            held.user_id = photo_visibility.user_id
            AND held.state = photo_visibility.state
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_visibility.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

-- ListPrivatePhotosUnder names a photo itself (when rel_path is a file) and
-- every photo beneath a folder that any account keeps in its private
-- collection. A published folder (#1754) or public share link (#1338) serves
-- none of them, because its visitors are nobody in particular.
-- name: ListPrivatePhotosUnder :many
SELECT DISTINCT
    rel_path
FROM
    photo_visibility
WHERE
    device_serial = sqlc.arg(device_serial)
    AND state = 'private'
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

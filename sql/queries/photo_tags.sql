-- Photo tags (#3567). A tag belongs to one account, so every query that
-- changes one names the account. A taken name_key is a unique violation the
-- caller turns into a conflict.
-- name: CreatePhotoTag :one
INSERT INTO
    photo_tags (user_id, name, name_key)
VALUES
    (sqlc.arg(user_id), sqlc.arg(name), sqlc.arg(name_key))
RETURNING *;

-- name: GetPhotoTag :one
SELECT
    *
FROM
    photo_tags
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id);

-- name: GetPhotoTagByKey :one
SELECT
    *
FROM
    photo_tags
WHERE
    user_id = sqlc.arg(user_id)
    AND name_key = sqlc.arg(name_key);

-- name: ListPhotoTags :many
SELECT
    *
FROM
    photo_tags
WHERE
    user_id = sqlc.arg(user_id)
ORDER BY
    name_key,
    id;

-- name: RenamePhotoTag :one
UPDATE photo_tags
SET
    name = sqlc.arg(name),
    name_key = sqlc.arg(name_key)
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id)
RETURNING *;

-- DeletePhotoTag takes the tag off every photo by cascade; the photos stay.
-- name: DeletePhotoTag :execrows
DELETE FROM photo_tags
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id);

-- The caller has already read the tag with GetPhotoTag, which is what ties
-- tag_id to an account here and in RemovePhotoTagItem.
-- name: AddPhotoTagItem :exec
INSERT INTO
    photo_tag_items (tag_id, device_serial, rel_path)
VALUES
    (sqlc.arg(tag_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (tag_id, device_serial, rel_path) DO NOTHING;

-- name: RemovePhotoTagItem :exec
DELETE FROM photo_tag_items
WHERE
    tag_id = sqlc.arg(tag_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- ListPhotoTagItems is every photo one account has tagged, with the tag each
-- row belongs to: the source of a tag filter and of the per-tag counts. The
-- caller checks access to each path and folds the rows into sets, so no order
-- is promised.
-- name: ListPhotoTagItems :many
SELECT
    photo_tag_items.tag_id,
    photo_tag_items.device_serial,
    photo_tag_items.rel_path
FROM
    photo_tag_items
    JOIN photo_tags ON photo_tags.id = photo_tag_items.tag_id
WHERE
    photo_tags.user_id = sqlc.arg(user_id);

-- ListPhotoTagsOnPhoto is every account's tags on one photo, each with the
-- account that owns it: whoever can open a photo sees its tags, and only the
-- owner changes them. The caller has already checked that the reader can
-- open the photo.
-- name: ListPhotoTagsOnPhoto :many
SELECT
    photo_tags.id,
    photo_tags.user_id,
    photo_tags.name,
    users.username
FROM
    photo_tag_items
    JOIN photo_tags ON photo_tags.id = photo_tag_items.tag_id
    JOIN users ON users.id = photo_tags.user_id
WHERE
    photo_tag_items.device_serial = sqlc.arg(device_serial)
    AND photo_tag_items.rel_path = sqlc.arg(rel_path)
ORDER BY
    photo_tags.name_key,
    photo_tags.id;

-- ListUserTagsOnItem lists only the caller's own tags on one file or folder.
-- Another account's tags on the same shared item are never returned.
-- name: ListUserTagsOnItem :many
SELECT
    photo_tags.id,
    photo_tags.user_id,
    photo_tags.name,
    photo_tags.name_key,
    photo_tags.created_at
FROM
    photo_tag_items
    JOIN photo_tags ON photo_tags.id = photo_tag_items.tag_id
WHERE
    photo_tags.user_id = sqlc.arg(user_id)
    AND photo_tag_items.device_serial = sqlc.arg(device_serial)
    AND photo_tag_items.rel_path = sqlc.arg(rel_path)
ORDER BY
    photo_tags.name_key,
    photo_tags.id;

-- DeletePhotoTagItemsUnder drops the tags on a deleted path, and on everything
-- under it when the path is a folder, for every account.
-- name: DeletePhotoTagItemsUnder :exec
DELETE FROM photo_tag_items
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoTagItems points tags at a moved file or folder, for every account.
-- It is MoveFavorites keyed on the tag: the count guard skips a row whose
-- destination already carries that tag, and DeletePhotoTagItemsUnder on the
-- old path clears those leftovers.
-- name: MovePhotoTagItems :exec
UPDATE photo_tag_items
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_tag_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_tag_items.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_tag_items.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_tag_items.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_tag_items AS held
        WHERE
            held.tag_id = photo_tag_items.tag_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_tag_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

-- ListPhotoTagItemsAt lists every tag row on one path with the account that
-- owns the tag, for a duplicate merge to carry each onto the copy that is
-- kept (#4185).
-- name: ListPhotoTagItemsAt :many
SELECT
    photo_tag_items.tag_id,
    photo_tags.user_id,
    photo_tag_items.added_at
FROM
    photo_tag_items
    JOIN photo_tags ON photo_tags.id = photo_tag_items.tag_id
WHERE
    photo_tag_items.device_serial = sqlc.arg(device_serial)
    AND photo_tag_items.rel_path = sqlc.arg(rel_path)
ORDER BY
    photo_tag_items.id;

-- CopyPhotoTagItem tags a photo with the time an earlier copy was tagged,
-- the copy a duplicate merge leaves on the kept photo. A tag the photo
-- already carries stays as it was.
-- name: CopyPhotoTagItem :exec
INSERT INTO
    photo_tag_items (tag_id, device_serial, rel_path, added_at)
VALUES
    (sqlc.arg(tag_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(added_at))
ON CONFLICT (tag_id, device_serial, rel_path) DO NOTHING;

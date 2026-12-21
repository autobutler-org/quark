-- Folders published as websites at /sites/<slug>/ (#1754).

-- PublishFolder adds a folder under a slug, and does nothing when the slug is
-- taken or the folder is already published.
-- name: PublishFolder :exec
INSERT INTO
    published_folders (slug, device_serial, rel_path)
VALUES
    (sqlc.arg(slug), sqlc.arg(device_serial), sqlc.arg(rel_path)) ON CONFLICT DO NOTHING;

-- name: GetPublishedFolderBySlug :one
SELECT
    device_serial,
    rel_path
FROM
    published_folders
WHERE
    slug = sqlc.arg(slug);

-- name: GetPublishedFolderSlug :one
SELECT
    slug
FROM
    published_folders
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: UnpublishFolder :exec
DELETE FROM published_folders
WHERE
    device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- MovePublishedFolders points the folders at or beneath a path at where it
-- moved, as MovePathAccessTree does for access rows.
-- name: MovePublishedFolders :exec
UPDATE published_folders
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    device_serial = sqlc.arg(old_device_serial)
    AND (
        rel_path = sqlc.arg(old_rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

-- DeletePublishedFoldersUnder unpublishes a path and everything beneath it.
-- name: DeletePublishedFoldersUnder :exec
DELETE FROM published_folders
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

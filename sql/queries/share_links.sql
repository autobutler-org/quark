-- Expiring public share links served at /s/<token> (#1338).

-- name: CreateShareLink :one
INSERT INTO
    share_links (
        token,
        device_serial,
        rel_path,
        created_by,
        password_hash,
        expires_at
    )
VALUES
    (
        sqlc.arg(token),
        sqlc.arg(device_serial),
        sqlc.arg(rel_path),
        sqlc.arg(created_by),
        sqlc.arg(password_hash),
        sqlc.arg(expires_at)
    )
RETURNING
    id,
    token,
    device_serial,
    rel_path,
    created_by,
    password_hash,
    expires_at,
    created_at,
    last_accessed_at,
    access_count;

-- name: GetShareLinkByToken :one
SELECT
    id,
    token,
    kind,
    device_serial,
    rel_path,
    created_by,
    password_hash,
    expires_at,
    created_at,
    last_accessed_at,
    access_count
FROM
    share_links
WHERE
    token = sqlc.arg(token);

-- name: GetShareLinkByID :one
SELECT
    sl.id,
    sl.token,
    sl.kind,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    u.username AS created_by_username,
    sl.password_hash,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count
FROM
    share_links sl
    JOIN users u ON u.id = sl.created_by
WHERE
    sl.id = sqlc.arg(id);

-- name: ListShareLinksByPath :many
SELECT
    sl.id,
    sl.token,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    u.username AS created_by_username,
    sl.password_hash,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count
FROM
    share_links sl
    JOIN users u ON u.id = sl.created_by
WHERE
    sl.kind = 'download'
    AND sl.device_serial = sqlc.arg(device_serial)
    AND sl.rel_path = sqlc.arg(rel_path)
ORDER BY
    sl.created_at DESC,
    sl.id DESC;

-- name: ListShareLinksByUser :many
SELECT
    sl.id,
    sl.token,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    u.username AS created_by_username,
    sl.password_hash,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count
FROM
    share_links sl
    JOIN users u ON u.id = sl.created_by
WHERE
    sl.kind = 'download'
    AND sl.created_by = sqlc.arg(created_by)
ORDER BY
    sl.created_at DESC,
    sl.id DESC;

-- name: ListAllShareLinks :many
SELECT
    sl.id,
    sl.token,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    u.username AS created_by_username,
    sl.password_hash,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count
FROM
    share_links sl
    JOIN users u ON u.id = sl.created_by
WHERE
    sl.kind = 'download'
ORDER BY
    sl.created_at DESC,
    sl.id DESC;

-- name: UpdateShareLinkExpiry :one
UPDATE share_links
SET
    expires_at = sqlc.arg(expires_at)
WHERE
    id = sqlc.arg(id)
RETURNING
    id,
    token,
    device_serial,
    rel_path,
    created_by,
    password_hash,
    expires_at,
    created_at,
    last_accessed_at,
    access_count;

-- name: RecordShareLinkAccess :exec
UPDATE share_links
SET
    access_count = access_count + 1,
    last_accessed_at = NOW()
WHERE
    id = sqlc.arg(id);

-- name: DeleteShareLink :execrows
DELETE FROM share_links
WHERE
    id = sqlc.arg(id);

-- DeleteExpiredShareLinks removes links whose expiry passed before cutoff,
-- returning each removed row so the sweeper can notify affected accounts.
-- name: DeleteExpiredShareLinks :many
DELETE FROM share_links
WHERE
    expires_at IS NOT NULL
    AND expires_at < sqlc.arg(cutoff)
RETURNING
    id,
    created_by,
    device_serial,
    rel_path;

-- MoveShareLinks points share links at or beneath a moved path to its new
-- location, in the same transaction as MovePathAccessTree.
-- name: MoveShareLinks :exec
UPDATE share_links
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    device_serial = sqlc.arg(old_device_serial)
    AND (
        rel_path = sqlc.arg(old_rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

-- DeleteShareLinksUnder removes share links at or beneath a deleted path.
-- name: DeleteShareLinksUnder :execrows
DELETE FROM share_links
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

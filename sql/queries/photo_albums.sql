-- name: CreateAlbum :one
INSERT INTO
    photo_albums (name, parent_id, user_id)
VALUES
    (
        sqlc.arg(name),
        sqlc.arg(parent_id),
        CAST(sqlc.arg(user_id) AS BIGINT)
    )
RETURNING *;

-- Album reads and writes are scoped to the owning account (#1912): another
-- account's album id reads as missing. The CAST keeps the nullable user_id
-- column (014) a plain id parameter.
-- name: GetAlbum :one
SELECT
    *
FROM
    photo_albums
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
LIMIT
    1;

-- name: ListAlbums :many
SELECT
    *
FROM
    photo_albums
WHERE
    user_id = CAST(sqlc.arg(user_id) AS BIGINT)
ORDER BY
    parent_id NULLS FIRST,
    name;

-- name: ListRootAlbums :many
SELECT
    *
FROM
    photo_albums
WHERE
    user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND parent_id IS NULL
ORDER BY
    name;

-- name: ListChildAlbums :many
SELECT
    *
FROM
    photo_albums
WHERE
    parent_id = sqlc.arg(parent_id)
ORDER BY
    name;

-- name: RenameAlbum :one
UPDATE photo_albums
SET
    name = sqlc.arg(name),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
RETURNING *;

-- name: MoveAlbum :one
UPDATE photo_albums
SET
    parent_id = sqlc.arg(parent_id),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
RETURNING *;

-- name: DeleteAlbum :exec
DELETE FROM photo_albums
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT);

-- name: AddPhotoToAlbum :one
INSERT INTO
    photo_album_items (album_id, device_serial, rel_path)
VALUES
    (sqlc.arg(album_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (album_id, device_serial, rel_path) DO UPDATE
SET
    added_at = photo_album_items.added_at -- no-op; keeps RETURNING from returning nothing
RETURNING *;

-- name: RemovePhotoFromAlbum :exec
DELETE FROM photo_album_items
WHERE
    album_id = sqlc.arg(album_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- DeletePhotoFromAllAlbums drops every album row for the path, and for
-- everything under it when the path is a folder. substr rather than LIKE, so a
-- '%' or '_' in a file name is not a wildcard.
-- name: DeletePhotoFromAllAlbums :exec
DELETE FROM photo_album_items
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveAlbumItems points album rows at a moved file, or at everything under a
-- moved folder. The count guard skips a row whose destination the album already
-- holds; DeletePhotoFromAllAlbums on the old path clears those leftovers.
-- name: MoveAlbumItems :exec
UPDATE photo_album_items
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_album_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_album_items.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_album_items.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_album_items.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_album_items AS held
        WHERE
            held.album_id = photo_album_items.album_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_album_items.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

-- name: ListAlbumItems :many
SELECT
    *
FROM
    photo_album_items
WHERE
    album_id = sqlc.arg(album_id)
ORDER BY
    added_at DESC;

-- name: CountAlbumItems :one
SELECT
    COUNT(*)
FROM
    photo_album_items
WHERE
    album_id = sqlc.arg(album_id);

-- ListAlbumsContainingPhoto lists the albums of one account that hold a photo.
-- name: ListAlbumsContainingPhoto :many
SELECT
    pa.*
FROM
    photo_albums pa
    JOIN photo_album_items pai ON pa.id = pai.album_id
WHERE
    pa.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND pai.device_serial = sqlc.arg(device_serial)
    AND pai.rel_path = sqlc.arg(rel_path)
ORDER BY
    pa.name;

-- ListAlbumItemsAt lists every album row on one path with the account that
-- owns the album, for a duplicate merge to carry each onto the copy that is
-- kept (#4185).
-- name: ListAlbumItemsAt :many
SELECT
    pai.album_id,
    pai.added_at,
    pa.user_id
FROM
    photo_album_items pai
    JOIN photo_albums pa ON pa.id = pai.album_id
WHERE
    pai.device_serial = sqlc.arg(device_serial)
    AND pai.rel_path = sqlc.arg(rel_path)
ORDER BY
    pai.id;

-- CopyAlbumItem puts a photo in an album with the time an earlier copy was
-- added, so a duplicate merge keeps the album's order. An album that already
-- holds the photo holds it once.
-- name: CopyAlbumItem :exec
INSERT INTO
    photo_album_items (album_id, device_serial, rel_path, added_at)
VALUES
    (sqlc.arg(album_id), sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(added_at))
ON CONFLICT (album_id, device_serial, rel_path) DO NOTHING;

-- CreateCollection makes a rule-based collection (#3570): an album whose
-- photos its rules choose. smart_type names the preset it started from
-- ('screenshots', 'documents'), NULL for one the account wrote itself; the
-- (user_id, smart_type) index keeps one of each preset per account.
-- name: CreateCollection :one
INSERT INTO
    photo_albums (name, parent_id, user_id, smart_type, rules)
VALUES
    (
        sqlc.arg(name),
        sqlc.arg(parent_id),
        CAST(sqlc.arg(user_id) AS BIGINT),
        sqlc.narg(smart_type),
        sqlc.arg(rules)
    )
RETURNING *;

-- GetAlbumBySmartType finds the account's album started from one preset.
-- name: GetAlbumBySmartType :one
SELECT
    *
FROM
    photo_albums
WHERE
    user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND smart_type = sqlc.arg(smart_type)
LIMIT
    1;

-- SetAlbumRules replaces a collection's rules. An album without rules is an
-- ordinary one and is left alone, so no hand-picked album turns into a
-- collection here.
-- name: SetAlbumRules :one
UPDATE photo_albums
SET
    rules = sqlc.arg(rules),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND rules IS NOT NULL
RETURNING *;

-- ConvertCollectionToAlbum makes a collection an ordinary album: no rules and
-- no preset, so the account can start the preset again.
-- name: ConvertCollectionToAlbum :one
UPDATE photo_albums
SET
    rules = NULL,
    smart_type = NULL,
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND rules IS NOT NULL
RETURNING *;

-- name: AddAlbumExclusion :exec
INSERT INTO
    photo_album_exclusions (album_id, device_serial, rel_path)
VALUES
    (sqlc.arg(album_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (album_id, device_serial, rel_path) DO NOTHING;

-- name: RemoveAlbumExclusion :exec
DELETE FROM photo_album_exclusions
WHERE
    album_id = sqlc.arg(album_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path);

-- name: ListAlbumExclusions :many
SELECT
    *
FROM
    photo_album_exclusions
WHERE
    album_id = sqlc.arg(album_id)
ORDER BY
    created_at DESC,
    id DESC;

-- name: DeleteAlbumExclusions :exec
DELETE FROM photo_album_exclusions
WHERE
    album_id = sqlc.arg(album_id);

-- DeleteAlbumExclusionsUnder drops the exclusions of a deleted path, and of
-- everything under it when the path is a folder. substr rather than LIKE, as
-- DeletePhotoFromAllAlbums does.
-- name: DeleteAlbumExclusionsUnder :exec
DELETE FROM photo_album_exclusions
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MoveAlbumExclusions points exclusions at a moved file or folder, so a photo
-- taken out of a collection stays out when it moves. The count guard and the
-- leftovers are handled as in MoveAlbumItems.
-- name: MoveAlbumExclusions :exec
UPDATE photo_album_exclusions
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_album_exclusions.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_album_exclusions.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_album_exclusions.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_album_exclusions.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_album_exclusions AS held
        WHERE
            held.album_id = photo_album_exclusions.album_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_album_exclusions.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

-- SetAlbumAutoAdd sets, pauses, or (with a NULL rule) removes an ordinary
-- album's auto-add rule (#3568). A collection is left alone: its rules already
-- choose everything it holds.
-- name: SetAlbumAutoAdd :one
UPDATE photo_albums
SET
    auto_add = sqlc.narg(auto_add),
    auto_add_paused = sqlc.arg(auto_add_paused),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND rules IS NULL
    AND smart_type IS NULL
RETURNING *;

-- ListAutoAddAlbums is every album whose auto-add rule is on, of every
-- account, for the sweep that fills them.
-- name: ListAutoAddAlbums :many
SELECT
    *
FROM
    photo_albums
WHERE
    auto_add IS NOT NULL
    AND NOT auto_add_paused
ORDER BY
    id;

-- AutoAddPhotoToAlbum puts a photo an auto-add rule matched in the album,
-- marked as the rule's, unless the account took it out of the album, which
-- one statement checks so a removal racing the sweep still wins. A photo the
-- album already holds keeps its row and its mark, so a hand-picked photo never
-- reads as auto-added. COUNT(*) = 0 and not NOT EXISTS, as in MoveAlbumItems.
-- name: AutoAddPhotoToAlbum :execrows
INSERT INTO
    photo_album_items (album_id, device_serial, rel_path, auto_added)
SELECT
    CAST(sqlc.arg(album_id) AS BIGINT),
    CAST(sqlc.arg(device_serial) AS TEXT),
    CAST(sqlc.arg(rel_path) AS TEXT),
    TRUE
WHERE
    (
        SELECT
            COUNT(*)
        FROM
            photo_album_exclusions e
        WHERE
            e.album_id = sqlc.arg(album_id)
            AND e.device_serial = sqlc.arg(device_serial)
            AND e.rel_path = sqlc.arg(rel_path)
    ) = 0
ON CONFLICT (album_id, device_serial, rel_path) DO NOTHING;

-- GetAlbumItem finds one photo's row in an album, for a cover to point at.
-- name: GetAlbumItem :one
SELECT
    *
FROM
    photo_album_items
WHERE
    album_id = sqlc.arg(album_id)
    AND device_serial = sqlc.arg(device_serial)
    AND rel_path = sqlc.arg(rel_path)
LIMIT
    1;

-- SetAlbumCover points an album's cover at one of its items (#4194).
-- name: SetAlbumCover :one
UPDATE photo_albums
SET
    cover_item_id = sqlc.arg(cover_item_id),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND user_id = CAST(sqlc.arg(user_id) AS BIGINT)
RETURNING *;

-- GetAlbumCoverItem is the item an album shows as its cover: the one
-- cover_item_id names while the album still holds it, else the photo added
-- last (#4194).
-- name: GetAlbumCoverItem :one
SELECT
    *
FROM
    photo_album_items
WHERE
    album_id = sqlc.arg(album_id)
ORDER BY
    CASE
        WHEN id = (
            SELECT
                pa.cover_item_id
            FROM
                photo_albums pa
            WHERE
                pa.id = photo_album_items.album_id
        ) THEN 0
        ELSE 1
    END,
    added_at DESC,
    id DESC
LIMIT
    1;

-- SetAlbumItemPosition places one item in its album's custom order (#4194).
-- name: SetAlbumItemPosition :exec
UPDATE photo_album_items
SET
    sort_position = sqlc.arg(sort_position)
WHERE
    id = sqlc.arg(id)
    AND album_id = sqlc.arg(album_id);

-- GetAlbumByID loads one album and its owner's account info so handlers can
-- check ownership or an explicit share in photo_album_shares (#1952).
-- name: GetAlbumByID :one
SELECT
    pa.*,
    CAST(COALESCE(u.username, '') AS TEXT) AS owner_username,
    CAST(COALESCE(u.status, '') AS TEXT) AS owner_status
FROM
    photo_albums pa
    LEFT JOIN users u ON u.id = pa.user_id
WHERE
    pa.id = sqlc.arg(id)
LIMIT
    1;

-- UpsertAlbumShare shares an album with an account or updates its role (#1952).
-- name: UpsertAlbumShare :one
INSERT INTO
    photo_album_shares (album_id, user_id, role, shared_by)
VALUES
    (
        sqlc.arg(album_id),
        sqlc.arg(user_id),
        sqlc.arg(role),
        sqlc.arg(shared_by)
    )
ON CONFLICT (album_id, user_id) DO UPDATE
SET
    role = EXCLUDED.role,
    shared_by = EXCLUDED.shared_by,
    updated_at = CURRENT_TIMESTAMP
RETURNING *;

-- DeleteAlbumShare stops sharing an album with one account (#1952).
-- name: DeleteAlbumShare :execrows
DELETE FROM photo_album_shares
WHERE
    album_id = sqlc.arg(album_id)
    AND user_id = sqlc.arg(user_id);

-- GetAlbumShare reads one account's share row on an album (#1952).
-- name: GetAlbumShare :one
SELECT
    *
FROM
    photo_album_shares
WHERE
    album_id = sqlc.arg(album_id)
    AND user_id = sqlc.arg(user_id)
LIMIT
    1;

-- ListAlbumShares lists every account an album is shared with, ordered by
-- username ignoring case (#1952).
-- name: ListAlbumShares :many
SELECT
    s.id,
    s.album_id,
    s.user_id,
    s.role,
    s.shared_by,
    s.created_at,
    s.updated_at,
    u.username
FROM
    photo_album_shares s
    JOIN users u ON u.id = s.user_id
WHERE
    s.album_id = sqlc.arg(album_id)
ORDER BY
    LOWER(u.username),
    s.user_id;

-- ListSharedAlbumsForUser lists every album another active account has shared
-- with the caller, along with the owner's username and the caller's role (#1952).
-- name: ListSharedAlbumsForUser :many
SELECT
    pa.*,
    s.role AS share_role,
    u.username AS owner_username
FROM
    photo_album_shares s
    JOIN photo_albums pa ON pa.id = s.album_id
    JOIN users u ON u.id = pa.user_id
WHERE
    s.user_id = sqlc.arg(user_id)
    AND u.status = 'active'
ORDER BY
    LOWER(pa.name),
    pa.id;

-- CountAlbumSharesForOwner counts how many accounts each of an owner's albums
-- is shared with (#1952).
-- name: CountAlbumSharesForOwner :many
SELECT
    pa.id AS album_id,
    COUNT(s.id) AS share_count
FROM
    photo_albums pa
    JOIN photo_album_shares s ON s.album_id = pa.id
WHERE
    pa.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
GROUP BY
    pa.id
ORDER BY
    pa.id;

-- CountAlbumShares counts how many accounts one album is shared with (#1952).
-- name: CountAlbumShares :one
SELECT
    COUNT(*)
FROM
    photo_album_shares
WHERE
    album_id = sqlc.arg(album_id);

-- ListAlbumAudience returns the album owner and every account the album is
-- shared with, for scoping real-time album events (#1952).
-- name: ListAlbumAudience :many
SELECT
    user_id
FROM
    (
        SELECT
            pa.user_id AS user_id
        FROM
            photo_albums pa
        WHERE
            pa.id = sqlc.arg(album_id)
            AND pa.user_id IS NOT NULL
        UNION
        SELECT
            s.user_id AS user_id
        FROM
            photo_album_shares s
        WHERE
            s.album_id = sqlc.arg(album_id)
    ) AS audience
ORDER BY
    user_id;

-- ListSharedAlbumPhotoPathsForUser returns every photo path currently in an
-- ordinary album that grants user_id view access through album sharing (#1952):
-- either an album another active account shared with user_id, or an album
-- owned by user_id that is shared (so the owner can also view photos a
-- contributor added from their own folder). Photos marked private by the
-- album's owner are excluded so sharing never leaks a private photo.
-- name: ListSharedAlbumPhotoPathsForUser :many
SELECT DISTINCT
    pai.device_serial,
    pai.rel_path
FROM
    photo_album_items pai
    JOIN photo_albums pa ON pa.id = pai.album_id
    JOIN users owner_u ON owner_u.id = pa.user_id
WHERE
    owner_u.status = 'active'
    AND pa.rules IS NULL
    AND pa.smart_type IS NULL
    AND (
        EXISTS (
            SELECT
                1
            FROM
                photo_album_shares s
            WHERE
                s.album_id = pa.id
                AND s.user_id = sqlc.arg(user_id)
        )
        OR (
            pa.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
            AND EXISTS (
                SELECT
                    1
                FROM
                    photo_album_shares s
                WHERE
                    s.album_id = pa.id
            )
        )
    )
    AND NOT EXISTS (
        SELECT
            1
        FROM
            photo_visibility pv
        WHERE
            pv.user_id = pa.user_id
            AND pv.state = 'private'
            AND pv.device_serial = pai.device_serial
            AND pv.rel_path = pai.rel_path
    )
ORDER BY
    pai.device_serial,
    pai.rel_path;

-- ListAccessibleAlbumsContainingPhoto lists both the caller's own albums and
-- active shared albums that hold a photo, for photo and video metadata (#1952).
-- name: ListAccessibleAlbumsContainingPhoto :many
SELECT
    pa.*
FROM
    photo_albums pa
    JOIN photo_album_items pai ON pa.id = pai.album_id
WHERE
    pai.device_serial = sqlc.arg(device_serial)
    AND pai.rel_path = sqlc.arg(rel_path)
    AND (
        pa.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        OR EXISTS (
            SELECT
                1
            FROM
                photo_album_shares s
                JOIN users owner_u ON owner_u.id = pa.user_id
            WHERE
                s.album_id = pa.id
                AND s.user_id = sqlc.arg(user_id)
                AND owner_u.status = 'active'
                AND NOT EXISTS (
                    SELECT
                        1
                    FROM
                        photo_visibility pv
                    WHERE
                        pv.user_id = pa.user_id
                        AND pv.state = 'private'
                        AND pv.device_serial = pai.device_serial
                        AND pv.rel_path = pai.rel_path
                )
        )
    )
ORDER BY
    pa.name,
    pa.id;

-- ListPrivatePhotoPathsForUser returns the paths one account keeps in its
-- private collection, used when hiding an album owner's private photos from
-- recipients (#1952).
-- name: ListPrivatePhotoPathsForUser :many
SELECT
    device_serial,
    rel_path
FROM
    photo_visibility
WHERE
    user_id = sqlc.arg(user_id)
    AND state = 'private'
ORDER BY
    device_serial,
    rel_path;

-- Guest upload links for photo albums (#4183), backed by share_links (#1338).

-- name: CreateGuestUploadLink :one
INSERT INTO
    share_links (
        token,
        kind,
        album_id,
        device_serial,
        rel_path,
        created_by,
        expires_at,
        max_uploads,
        max_bytes
    )
VALUES
    (
        sqlc.arg(token),
        'guest_upload',
        CAST(sqlc.arg(album_id) AS BIGINT),
        sqlc.arg(device_serial),
        sqlc.arg(rel_path),
        sqlc.arg(created_by),
        sqlc.arg(expires_at),
        sqlc.arg(max_uploads),
        sqlc.arg(max_bytes)
    )
RETURNING
    id,
    token,
    kind,
    album_id,
    device_serial,
    rel_path,
    created_by,
    expires_at,
    created_at,
    last_accessed_at,
    access_count,
    max_uploads,
    max_bytes,
    uploaded_count,
    uploaded_bytes;

-- name: GetGuestUploadLinkByID :one
SELECT
    sl.id,
    sl.token,
    sl.kind,
    sl.album_id,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count,
    sl.max_uploads,
    sl.max_bytes,
    sl.uploaded_count,
    sl.uploaded_bytes
FROM
    share_links sl
WHERE
    sl.id = sqlc.arg(id)
    AND sl.album_id = CAST(sqlc.arg(album_id) AS BIGINT)
    AND sl.kind = 'guest_upload'
LIMIT
    1;

-- name: ListGuestUploadLinksByAlbum :many
SELECT
    sl.id,
    sl.token,
    sl.kind,
    sl.album_id,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count,
    sl.max_uploads,
    sl.max_bytes,
    sl.uploaded_count,
    sl.uploaded_bytes
FROM
    share_links sl
WHERE
    sl.album_id = CAST(sqlc.arg(album_id) AS BIGINT)
    AND sl.kind = 'guest_upload'
ORDER BY
    sl.created_at DESC,
    sl.id DESC;

-- GetGuestUploadLinkByToken loads one write-only album upload link together
-- with the album's display name and owner status. Download share links are
-- excluded by kind so a read-only token can never accept uploads.
-- name: GetGuestUploadLinkByToken :one
SELECT
    sl.id,
    sl.token,
    sl.album_id,
    sl.device_serial,
    sl.rel_path,
    sl.created_by,
    sl.expires_at,
    sl.created_at,
    sl.last_accessed_at,
    sl.access_count,
    sl.max_uploads,
    sl.max_bytes,
    sl.uploaded_count,
    sl.uploaded_bytes,
    pa.name AS album_name,
    pa.user_id AS album_owner_id,
    pa.smart_type AS album_smart_type,
    pa.rules AS album_rules,
    CAST(COALESCE(u.status, '') AS TEXT) AS owner_status
FROM
    share_links sl
    JOIN photo_albums pa ON pa.id = sl.album_id
    LEFT JOIN users u ON u.id = pa.user_id
WHERE
    sl.token = sqlc.arg(token)
    AND sl.kind = 'guest_upload'
LIMIT
    1;

-- ReserveGuestUploadQuota atomically increments a guest upload link's upload
-- counters only when the link is still active, unrevoked, and within its
-- per-link photo count and total byte caps. Returns zero rows when refused so
-- concurrent uploads cannot race past either limit.
-- name: ReserveGuestUploadQuota :execrows
UPDATE share_links
SET
    uploaded_count = uploaded_count + 1,
    uploaded_bytes = uploaded_bytes + sqlc.arg(file_bytes),
    access_count = access_count + 1,
    last_accessed_at = NOW()
WHERE
    id = sqlc.arg(id)
    AND kind = 'guest_upload'
    AND (expires_at IS NULL OR expires_at > sqlc.arg(now))
    AND uploaded_count + 1 <= max_uploads
    AND uploaded_bytes + sqlc.arg(file_bytes) <= max_bytes;

-- RecordGuestUploadContribution tracks how many photos and bytes each guest
-- display name (or empty string for an unnamed guest) contributed via a link.
-- name: RecordGuestUploadContribution :exec
INSERT INTO
    guest_upload_contributions (
        link_id,
        guest_name,
        photo_count,
        total_bytes,
        last_uploaded_at
    )
VALUES
    (
        sqlc.arg(link_id),
        sqlc.arg(guest_name),
        1,
        sqlc.arg(file_bytes),
        NOW()
    )
ON CONFLICT (link_id, guest_name) DO UPDATE
SET
    photo_count = guest_upload_contributions.photo_count + 1,
    total_bytes = guest_upload_contributions.total_bytes + EXCLUDED.total_bytes,
    last_uploaded_at = NOW();

-- ListGuestUploadContributionsByAlbum lists contributor summaries for every
-- guest upload link on one album so the owner sees who added how many photos.
-- name: ListGuestUploadContributionsByAlbum :many
SELECT
    c.link_id,
    c.guest_name,
    c.photo_count,
    c.total_bytes,
    c.last_uploaded_at
FROM
    guest_upload_contributions c
    JOIN share_links sl ON sl.id = c.link_id
WHERE
    sl.album_id = CAST(sqlc.arg(album_id) AS BIGINT)
    AND sl.kind = 'guest_upload'
ORDER BY
    c.link_id,
    c.photo_count DESC,
    c.last_uploaded_at DESC,
    c.guest_name ASC;

-- AddGuestPhotoToAlbum adds a guest-uploaded photo to an album and marks it
-- with guest attribution ("Added by a guest" + optional guest display name).
-- name: AddGuestPhotoToAlbum :one
INSERT INTO
    photo_album_items (
        album_id,
        device_serial,
        rel_path,
        added_by_guest,
        guest_name
    )
VALUES
    (
        sqlc.arg(album_id),
        sqlc.arg(device_serial),
        sqlc.arg(rel_path),
        TRUE,
        sqlc.arg(guest_name)
    )
ON CONFLICT (album_id, device_serial, rel_path) DO UPDATE
SET
    added_by_guest = TRUE,
    guest_name = CASE
        WHEN photo_album_items.guest_name = '' THEN EXCLUDED.guest_name
        ELSE photo_album_items.guest_name
    END
RETURNING *;

-- RegisterPhotoBackupDevice finds or makes the row for one of an account's
-- devices (#3569). The platform follows what the device says now.
-- name: RegisterPhotoBackupDevice :one
INSERT INTO photo_backup_devices (user_id, client_id, platform)
VALUES (sqlc.arg(user_id), sqlc.arg(client_id), sqlc.arg(platform))
ON CONFLICT (user_id, client_id) DO UPDATE SET platform = excluded.platform
RETURNING *;

-- SetPhotoBackupStatus updates the unified per-phone status snapshot reported
-- by a device (#3701). Optional identity fields (label, backup_enabled,
-- target_serial, last_finished_at) keep their previous value when NULL so
-- older callers do not wipe them; library snapshot fields clear when a device
-- reports no library.
-- name: SetPhotoBackupStatus :exec
UPDATE photo_backup_devices
SET
    label = COALESCE(sqlc.narg(label), label),
    backup_enabled = COALESCE(sqlc.narg(backup_enabled), backup_enabled),
    target_serial = COALESCE(sqlc.narg(target_serial), target_serial),
    library_access = sqlc.arg(library_access),
    library_count = sqlc.arg(library_count),
    safe_count = sqlc.arg(safe_count),
    pending_count = sqlc.arg(pending_count),
    failed_count = sqlc.arg(failed_count),
    waiting_icloud_count = sqlc.arg(waiting_icloud_count),
    removed_on_quark_count = sqlc.arg(removed_on_quark_count),
    library_newest_at = sqlc.arg(library_newest_at),
    newest_safe_at = sqlc.arg(newest_safe_at),
    last_finished_at = COALESCE(sqlc.narg(last_finished_at), last_finished_at),
    library_checked_at = sqlc.arg(library_checked_at),
    server_count_at_report = sqlc.arg(server_count_at_report)
WHERE id = sqlc.arg(id);

-- BumpPhotoHashEpoch atomically increments the monotonic photo library hash
-- epoch in settings and returns the new epoch (#3701).
-- name: BumpPhotoHashEpoch :one
INSERT INTO settings (key, value)
VALUES ('photos.hashEpoch', '1')
ON CONFLICT (key) DO UPDATE
SET value = CAST(
    CASE
        WHEN settings.value ~ '^[0-9]+$' THEN CAST(settings.value AS BIGINT)
        ELSE 0
    END + 1 AS TEXT
)
RETURNING CAST(value AS BIGINT) AS epoch;

-- name: SetPhotoBackupLastUpload :exec
UPDATE photo_backup_devices
SET last_upload_at = sqlc.arg(last_upload_at)
WHERE id = sqlc.arg(id);

-- name: ListPhotoBackupDevices :many
SELECT *
FROM photo_backup_devices
WHERE user_id = sqlc.arg(user_id)
ORDER BY id;

-- name: DeletePhotoBackupDevice :execrows
DELETE FROM photo_backup_devices
WHERE user_id = sqlc.arg(user_id) AND client_id = sqlc.arg(client_id);

-- name: AddPhotoBackupUpload :execrows
INSERT INTO photo_backup_uploads (backup_device_id, device_serial, rel_path)
VALUES (sqlc.arg(backup_device_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (backup_device_id, device_serial, rel_path) DO NOTHING;

-- name: CountPhotoBackupUploads :one
SELECT COUNT(*)
FROM photo_backup_uploads
WHERE backup_device_id = sqlc.arg(backup_device_id);

-- NewestPhotoBackupTakenAt is the latest capture date among the photos a
-- device copied, from the dates the library index read out of each photo. No
-- row when none of them has a date yet.
-- name: NewestPhotoBackupTakenAt :one
SELECT photo_hashes.taken_at
FROM photo_backup_uploads
JOIN photo_hashes
    ON photo_hashes.device_serial = photo_backup_uploads.device_serial
    AND photo_hashes.rel_path = photo_backup_uploads.rel_path
WHERE
    photo_backup_uploads.backup_device_id = sqlc.arg(backup_device_id)
    AND photo_hashes.taken_at IS NOT NULL
ORDER BY photo_hashes.taken_at DESC
LIMIT 1;

-- ListPhotoBackupUploadsAt returns every device upload provenance row pointing
-- at one photo, alongside its owning user_id, so duplicate merges can carry
-- backup provenance onto the kept copy for accounts that can read it (#3701).
-- name: ListPhotoBackupUploadsAt :many
SELECT u.backup_device_id, d.user_id
FROM photo_backup_uploads u
JOIN photo_backup_devices d ON d.id = u.backup_device_id
WHERE u.device_serial = sqlc.arg(device_serial) AND u.rel_path = sqlc.arg(rel_path)
ORDER BY u.backup_device_id;

-- ListSharedAlbumBackupSummariesForUser lists every shared album visible to
-- user_id (either owned by user_id and shared with someone, or shared with
-- user_id by another active account) with its count of non-private photos
-- (#3701).
-- name: ListSharedAlbumBackupSummariesForUser :many
SELECT
    pa.id AS album_id,
    pa.name,
    owner_u.username AS owner_username,
    CAST(COALESCE(pa.user_id, 0) AS BIGINT) AS owner_user_id,
    COUNT(pai.id) AS item_count
FROM
    photo_albums pa
    JOIN users owner_u ON owner_u.id = pa.user_id
    LEFT JOIN photo_album_items pai
        ON pai.album_id = pa.id
        AND NOT EXISTS (
            SELECT 1
            FROM photo_visibility pv
            WHERE
                pv.user_id = pa.user_id
                AND pv.state = 'private'
                AND pv.device_serial = pai.device_serial
                AND pv.rel_path = pai.rel_path
        )
WHERE
    owner_u.status = 'active'
    AND pa.rules IS NULL
    AND pa.smart_type IS NULL
    AND (
        EXISTS (
            SELECT 1
            FROM photo_album_shares s
            WHERE s.album_id = pa.id AND s.user_id = sqlc.arg(user_id)
        )
        OR (
            pa.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
            AND EXISTS (
                SELECT 1
                FROM photo_album_shares s
                WHERE s.album_id = pa.id
            )
        )
    )
GROUP BY
    pa.id,
    pa.name,
    owner_u.username,
    pa.user_id
ORDER BY
    LOWER(pa.name),
    pa.id;

-- DeletePhotoBackupUploadsUnder drops the record of a deleted path, and of
-- everything under it when the path is a folder, for every device.
-- name: DeletePhotoBackupUploadsUnder :exec
DELETE FROM photo_backup_uploads
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoBackupUploads points the records at a moved file or folder. The
-- count guard skips a row whose destination the same device already has, as
-- in MoveFavorites; DeletePhotoBackupUploadsUnder on the old path clears
-- those leftovers.
-- name: MovePhotoBackupUploads :exec
UPDATE photo_backup_uploads
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_backup_uploads.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_backup_uploads.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_backup_uploads.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_backup_uploads.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_backup_uploads AS held
        WHERE
            held.backup_device_id = photo_backup_uploads.backup_device_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_backup_uploads.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

-- RegisterPhotoBackupDevice finds or makes the row for one of an account's
-- devices (#3569). The platform follows what the device says now.
-- name: RegisterPhotoBackupDevice :one
INSERT INTO photo_backup_devices (user_id, client_id, platform)
VALUES (sqlc.arg(user_id), sqlc.arg(client_id), sqlc.arg(platform))
ON CONFLICT (user_id, client_id) DO UPDATE SET platform = excluded.platform
RETURNING *;

-- SetPhotoBackupLibrary stores what a device said about its own photo
-- library. All three are NULL for a device that cannot read it.
-- name: SetPhotoBackupLibrary :exec
UPDATE photo_backup_devices
SET
    library_count = sqlc.arg(library_count),
    library_newest_at = sqlc.arg(library_newest_at),
    library_checked_at = sqlc.arg(library_checked_at)
WHERE id = sqlc.arg(id);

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

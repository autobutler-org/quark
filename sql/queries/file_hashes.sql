-- The content hashes of files that are not library photos or videos
-- (134_file_hashes), written and read by internal/photos and internal/files.
--
-- What sits under a folder at rel_path is the range from rel_path || '/' up to
-- rel_path || '0' ('0' is the byte after '/'), which the primary key serves.

-- name: UpsertFileHash :exec
INSERT INTO file_hashes (device_serial, rel_path, content_hash, file_size, mod_time)
VALUES (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(content_hash), sqlc.arg(file_size), sqlc.arg(mod_time))
ON CONFLICT (device_serial, rel_path) DO UPDATE SET
    content_hash = excluded.content_hash,
    file_size    = excluded.file_size,
    mod_time     = excluded.mod_time;

-- ListFilesByContentHashes returns every file stored with one of the given
-- hashes, a JSON array in TEXT (db.MarshalStringList).
-- name: ListFilesByContentHashes :many
SELECT device_serial, rel_path, content_hash, file_size, mod_time
FROM file_hashes
WHERE content_hash IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(hashes) AS TEXT) AS JSONB)))
ORDER BY device_serial, rel_path;

-- ListFilesWithoutHash returns the next page of indexed files on a device whose
-- content hash is not known, in (dir, name) order after (after_dir,
-- after_name). A hash is known when a row holds one for the size and
-- modified time the index has; photo_hashes keeps microseconds, and is
-- compared by the second as the phones' check does. Empty files and the
-- drive's own backups folder (storageutil.BackupsDir) are never hashed.
-- name: ListFilesWithoutHash :many
SELECT f.dir, f.name, f.size, f.mod_time
FROM file_index AS f
WHERE f.serial = sqlc.arg(serial)
  AND f.is_dir = FALSE
  AND f.size > 0
  AND f.dir <> 'backups'
  AND NOT (f.dir >= 'backups/' AND f.dir < 'backups0')
  AND f.dir >= sqlc.arg(after_dir)
  AND (f.dir > sqlc.arg(after_dir) OR f.name > sqlc.arg(after_name))
  AND NOT EXISTS (
      SELECT 1 FROM file_hashes AS h
      WHERE h.device_serial = f.serial
        AND h.rel_path = CASE WHEN f.dir = '' THEN f.name ELSE f.dir || '/' || f.name END
        AND h.file_size = f.size
        AND h.mod_time = f.mod_time
  )
  AND NOT EXISTS (
      SELECT 1 FROM photo_hashes AS p
      WHERE p.device_serial = f.serial COLLATE "default"
        AND p.rel_path = (CASE WHEN f.dir = '' THEN f.name ELSE f.dir || '/' || f.name END) COLLATE "default"
        AND p.content_hash IS NOT NULL
        AND p.file_size = f.size
        AND FLOOR(EXTRACT(EPOCH FROM p.file_mtime)) = FLOOR(f.mod_time / 1000000000.0)
  )
ORDER BY f.dir, f.name
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- DeleteOrphanFileHashes drops a device's hashes of files the index does not
-- hold. Only a finished walk of the device makes the index worth believing.
-- name: DeleteOrphanFileHashes :execrows
DELETE FROM file_hashes AS h
WHERE h.device_serial = sqlc.arg(device_serial)
  AND NOT EXISTS (
      SELECT 1 FROM file_index AS f
      WHERE f.serial = h.device_serial
        AND f.is_dir = FALSE
        AND (CASE WHEN f.dir = '' THEN f.name ELSE f.dir || '/' || f.name END) = h.rel_path
  );

-- DeleteFileHashesUnder drops the hash of a deleted path, and of everything
-- under it when the path is a folder.
-- name: DeleteFileHashesUnder :exec
DELETE FROM file_hashes
WHERE device_serial = sqlc.arg(device_serial)
  AND (
      rel_path = sqlc.arg(rel_path)
      OR (rel_path >= CAST(sqlc.arg(rel_path) AS TEXT) || '/' AND rel_path < CAST(sqlc.arg(rel_path) AS TEXT) || '0')
  );

-- MoveFileHashes points the hashes at a moved file or folder. The caller
-- clears the destination first (DeleteFileHashesUnder).
-- name: MoveFileHashes :exec
UPDATE file_hashes
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || SUBSTR(rel_path, LENGTH(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE device_serial = sqlc.arg(old_device_serial)
  AND (
      rel_path = sqlc.arg(old_rel_path)
      OR (rel_path >= CAST(sqlc.arg(old_rel_path) AS TEXT) || '/' AND rel_path < CAST(sqlc.arg(old_rel_path) AS TEXT) || '0')
  );

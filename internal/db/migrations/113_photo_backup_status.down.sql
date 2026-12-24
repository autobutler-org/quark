DROP INDEX IF EXISTS idx_photo_hashes_original_content_hash;

ALTER TABLE photo_hashes
    DROP COLUMN IF EXISTS original_content_hash,
    DROP COLUMN IF EXISTS file_mtime,
    DROP COLUMN IF EXISTS file_size;

ALTER TABLE photo_backup_devices
    DROP COLUMN IF EXISTS server_count_at_report,
    DROP COLUMN IF EXISTS last_finished_at,
    DROP COLUMN IF EXISTS newest_safe_at,
    DROP COLUMN IF EXISTS removed_on_quark_count,
    DROP COLUMN IF EXISTS waiting_icloud_count,
    DROP COLUMN IF EXISTS failed_count,
    DROP COLUMN IF EXISTS pending_count,
    DROP COLUMN IF EXISTS safe_count,
    DROP COLUMN IF EXISTS library_access,
    DROP COLUMN IF EXISTS target_serial,
    DROP COLUMN IF EXISTS backup_enabled,
    DROP COLUMN IF EXISTS label;

-- Unified phone photo backup status (#3701):
-- 1. Track file size, modification time, and pre-edit content hash on
--    photo_hashes so hash verification catches out-of-band overwrites and
--    keeps Quark-edited photos recognized as safe.
-- 2. Store per-phone status snapshots (label, settings, access level, verified
--    counts, and server upload count at report time) on photo_backup_devices.
ALTER TABLE photo_hashes
    ADD COLUMN file_size BIGINT,
    ADD COLUMN file_mtime TIMESTAMPTZ,
    ADD COLUMN original_content_hash TEXT;

CREATE INDEX idx_photo_hashes_original_content_hash
    ON photo_hashes (original_content_hash)
    WHERE original_content_hash IS NOT NULL;

ALTER TABLE photo_backup_devices
    ADD COLUMN label TEXT NOT NULL DEFAULT '',
    ADD COLUMN backup_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN target_serial TEXT NOT NULL DEFAULT '',
    ADD COLUMN library_access TEXT,
    ADD COLUMN safe_count BIGINT,
    ADD COLUMN pending_count BIGINT,
    ADD COLUMN failed_count BIGINT,
    ADD COLUMN waiting_icloud_count BIGINT,
    ADD COLUMN removed_on_quark_count BIGINT,
    ADD COLUMN newest_safe_at TIMESTAMPTZ,
    ADD COLUMN last_finished_at TIMESTAMPTZ,
    ADD COLUMN server_count_at_report BIGINT;

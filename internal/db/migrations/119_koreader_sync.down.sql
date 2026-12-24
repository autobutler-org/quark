DROP INDEX IF EXISTS idx_koreader_unmatched_progress_user_updated;
DROP TABLE IF EXISTS koreader_unmatched_progress;

DROP INDEX IF EXISTS idx_koreader_sync_state_path;
DROP TABLE IF EXISTS koreader_sync_state;

ALTER TABLE device_passwords
    DROP COLUMN IF EXISTS koreader_verifiers;

DROP INDEX IF EXISTS idx_book_library_filename_md5;
DROP INDEX IF EXISTS idx_book_library_koreader_hash;

ALTER TABLE book_library
    DROP COLUMN IF EXISTS filename_md5,
    DROP COLUMN IF EXISTS koreader_hash;

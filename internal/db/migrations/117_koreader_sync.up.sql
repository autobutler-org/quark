-- KOReader Progress sync (#4922):
-- 1. Partial-MD5 and filename-MD5 hashes on book_library for sub-millisecond
--    document matching without reading disk during HTTP requests.
-- 2. Salted SHA-256 verifiers over MD5(password) forms on device_passwords for
--    books:koreader credentials (raw MD5 is never stored).
-- 3. Companion koreader_sync_state table beside reading_state to preserve
--    KOReader's raw XPointer, raw device name, and device_id for lossless
--    KOReader-to-KOReader sync and the close-echo guard.
-- 4. Capped per-user koreader_unmatched_progress fallback table (<= 500 rows
--    per user) for sideloaded books not yet in Quark.

ALTER TABLE book_library
    ADD COLUMN koreader_hash TEXT NOT NULL DEFAULT '',
    ADD COLUMN filename_md5 TEXT NOT NULL DEFAULT '';

CREATE INDEX idx_book_library_koreader_hash
    ON book_library (koreader_hash)
    WHERE koreader_hash <> '';

CREATE INDEX idx_book_library_filename_md5
    ON book_library (filename_md5)
    WHERE filename_md5 <> '';

ALTER TABLE device_passwords
    ADD COLUMN koreader_verifiers BYTEA;

CREATE TABLE koreader_sync_state (
    user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path TEXT NOT NULL,
    xpointer TEXT NOT NULL DEFAULT '',
    raw_device TEXT NOT NULL DEFAULT '',
    device_id TEXT NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, device_serial, rel_path)
);

CREATE INDEX idx_koreader_sync_state_path
    ON koreader_sync_state (device_serial, rel_path);

CREATE TABLE koreader_unmatched_progress (
    user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    document TEXT NOT NULL,
    progress TEXT NOT NULL DEFAULT '',
    percentage DOUBLE PRECISION NOT NULL DEFAULT 0,
    device TEXT NOT NULL DEFAULT '',
    device_id TEXT NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, document)
);

CREATE INDEX idx_koreader_unmatched_progress_user_updated
    ON koreader_unmatched_progress (user_id, updated_at ASC, document ASC);

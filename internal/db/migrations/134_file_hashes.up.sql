-- The SHA-256 of files that are not library photos or videos (#5577), so a
-- client can ask whether the Quark already holds a document before sending it.
--
-- Photos and videos keep theirs in photo_hashes. Documents are not rows there:
-- duplicate detection and the phones' known-hashes check read every row, in
-- this release and in the previous one during a rolling upgrade, and would
-- answer with documents. They are not columns on file_index either: its rows
-- are dropped whenever a drive is unplugged, and hashing a drive again reads
-- all of it.
--
-- file_size and mod_time (Unix nanoseconds) are what the file had when it was
-- hashed. A row counts only while the file still has both, so a row left
-- behind by the previous release is never believed.
--
-- Paths compare byte by byte so a folder's subtree is a range of rel_path.
CREATE TABLE file_hashes (
    device_serial TEXT COLLATE "C" NOT NULL,
    rel_path TEXT COLLATE "C" NOT NULL,
    content_hash TEXT NOT NULL,
    file_size BIGINT NOT NULL,
    mod_time BIGINT NOT NULL,
    PRIMARY KEY (device_serial, rel_path)
);

CREATE INDEX idx_file_hashes_content_hash ON file_hashes (content_hash);

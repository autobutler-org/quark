-- Guest upload links (#4183): extends share_links (#1338) so an album owner can
-- create an expiring write-only upload link for one ordinary photo album,
-- reusing share_links' token, expiry, revoke, folder-move, and hourly cleanup
-- machinery instead of building a second link table.
--
-- Also records guest attribution on photo_album_items (survives link revocation
-- and library backup/restore) and per-link contributor summaries in
-- guest_upload_contributions (cascades automatically when a link is removed).
ALTER TABLE share_links
    ADD COLUMN kind TEXT NOT NULL DEFAULT 'download' CHECK (kind IN ('download', 'guest_upload')),
    ADD COLUMN album_id BIGINT REFERENCES photo_albums (id) ON DELETE CASCADE,
    ADD COLUMN max_uploads BIGINT NOT NULL DEFAULT 0 CHECK (max_uploads >= 0),
    ADD COLUMN max_bytes BIGINT NOT NULL DEFAULT 0 CHECK (max_bytes >= 0),
    ADD COLUMN uploaded_count BIGINT NOT NULL DEFAULT 0 CHECK (uploaded_count >= 0),
    ADD COLUMN uploaded_bytes BIGINT NOT NULL DEFAULT 0 CHECK (uploaded_bytes >= 0),
    ADD CONSTRAINT chk_share_links_kind_album CHECK (
        (kind = 'download' AND album_id IS NULL)
        OR (kind = 'guest_upload' AND album_id IS NOT NULL)
    );

CREATE INDEX idx_share_links_album ON share_links (album_id, created_at DESC)
WHERE
    album_id IS NOT NULL;

CREATE TABLE guest_upload_contributions (
    link_id BIGINT NOT NULL REFERENCES share_links (id) ON DELETE CASCADE,
    guest_name TEXT NOT NULL DEFAULT '',
    photo_count BIGINT NOT NULL DEFAULT 0 CHECK (photo_count >= 0),
    total_bytes BIGINT NOT NULL DEFAULT 0 CHECK (total_bytes >= 0),
    last_uploaded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (link_id, guest_name)
);

ALTER TABLE photo_album_items
    ADD COLUMN added_by_guest BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN guest_name TEXT NOT NULL DEFAULT '';

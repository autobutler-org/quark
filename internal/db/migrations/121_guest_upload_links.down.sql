ALTER TABLE photo_album_items
    DROP COLUMN IF EXISTS guest_name,
    DROP COLUMN IF EXISTS added_by_guest;

DROP TABLE IF EXISTS guest_upload_contributions;

DROP INDEX IF EXISTS idx_share_links_album;

ALTER TABLE share_links
    DROP CONSTRAINT IF EXISTS chk_share_links_kind_album,
    DROP COLUMN IF EXISTS uploaded_bytes,
    DROP COLUMN IF EXISTS uploaded_count,
    DROP COLUMN IF EXISTS max_bytes,
    DROP COLUMN IF EXISTS max_uploads,
    DROP COLUMN IF EXISTS album_id,
    DROP COLUMN IF EXISTS kind;

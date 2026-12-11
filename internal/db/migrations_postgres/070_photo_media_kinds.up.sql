-- The PostgreSQL half of 070_photo_media_kinds: a bit set of the kinds of
-- media a photo or video is, NULL until the file has been read (#4178).
ALTER TABLE photo_hashes ADD COLUMN media_kinds BIGINT;

-- The PostgreSQL half of 070_album_cover_and_order: an album's cover photo and
-- its custom order (#4194). See the SQLite migration for what each column
-- holds.
ALTER TABLE photo_albums ADD COLUMN cover_item_id BIGINT;

ALTER TABLE photo_album_items ADD COLUMN sort_position BIGINT;

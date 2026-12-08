-- The PostgreSQL half of 064_album_auto_add: an ordinary album's auto-add
-- rule (#3568), whether it is paused, and the items it added.
ALTER TABLE photo_albums ADD COLUMN auto_add TEXT;
ALTER TABLE photo_albums ADD COLUMN auto_add_paused BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE photo_album_items ADD COLUMN auto_added BOOLEAN NOT NULL DEFAULT FALSE;

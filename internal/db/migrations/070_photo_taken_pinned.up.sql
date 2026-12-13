-- The PostgreSQL half of 070_photo_taken_pinned: taken_at holds a capture
-- date a Google Takeout import recorded, which an EXIF reread keeps (#4446).
ALTER TABLE photo_hashes ADD COLUMN taken_pinned BOOLEAN NOT NULL DEFAULT FALSE;

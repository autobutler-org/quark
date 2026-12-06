DROP INDEX IF EXISTS idx_photo_album_exclusions_path;
DROP TABLE photo_album_exclusions;
ALTER TABLE photo_albums DROP COLUMN rules;

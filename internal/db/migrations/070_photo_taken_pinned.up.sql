-- A capture date that did not come from the photo's own EXIF (#4446): Google
-- Takeout keeps the date a person corrected in Google Photos in a JSON file
-- beside the photo, and the import records it here without rewriting the
-- file. taken_pinned says taken_at is that date, so rereading the EXIF (a
-- thumbnail render, the backfill) keeps it rather than putting the camera's
-- date back. Like the rest of photo_hashes, it goes when the row does.
ALTER TABLE photo_hashes ADD COLUMN taken_pinned BOOLEAN NOT NULL DEFAULT FALSE;

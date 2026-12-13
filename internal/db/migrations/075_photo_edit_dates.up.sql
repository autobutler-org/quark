-- The PostgreSQL half of 075_photo_edit_dates: a photo's corrected capture
-- date and its time zone on its photo_edits row (#4174).
ALTER TABLE photo_edits ADD COLUMN taken_at TIMESTAMPTZ;
ALTER TABLE photo_edits ADD COLUMN taken_offset_minutes BIGINT;

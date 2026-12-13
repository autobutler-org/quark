-- A photo's corrected capture date and the time zone it was taken in
-- (#4174), kept on its photo_edits row beside a location edit so the file is
-- never touched. taken_at NULL is no date edit. The camera's own date stays
-- in photo_hashes.taken_at, so reverting clears these columns, and a row left
-- with no edit is deleted.
ALTER TABLE photo_edits ADD COLUMN taken_at DATETIME;
-- Minutes east of UTC; NULL when the zone is unknown.
ALTER TABLE photo_edits ADD COLUMN taken_offset_minutes INTEGER;

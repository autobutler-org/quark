-- The size in bytes of the video embedded in a motion photo, the kind an
-- Android phone writes into the same file as the still (#3502). It is derived
-- from the file and never written back to it: NULL until the file has been
-- looked at, 0 for a photo with no playable video inside it. It sits beside
-- the hashes for the reason taken_at does: photo_hashes is already the one
-- derived row per photo, dropped when the file moves or goes.
ALTER TABLE photo_hashes ADD COLUMN motion_video_bytes INTEGER;

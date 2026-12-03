-- The PostgreSQL half of 058_photo_motion_video: the size of the video
-- embedded in a motion photo, NULL until the file has been looked at and 0
-- when it holds none (#3502).
ALTER TABLE photo_hashes ADD COLUMN motion_video_bytes BIGINT;

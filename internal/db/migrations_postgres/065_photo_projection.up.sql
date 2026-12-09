-- The PostgreSQL half of 065_photo_projection: how a photo is projected,
-- 'panorama' or 'sphere', NULL until the file has been read and '' for a
-- flat photo (#4505).
ALTER TABLE photo_hashes ADD COLUMN projection TEXT;

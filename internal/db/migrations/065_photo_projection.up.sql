-- How a photo is projected, for the grid to mark panoramas and 360 photos
-- (#4505): 'panorama' or 'sphere', read from the file's GPano XMP tags or its
-- aspect ratio (photoutil.DetectProjection). It is derived from the file and
-- never written back to it: NULL until the file has been read, '' for a flat
-- photo. It sits on photo_hashes beside motion_video_bytes for the same
-- reason: photo_hashes is the one derived row per photo, dropped when the
-- file moves or goes.
ALTER TABLE photo_hashes ADD COLUMN projection TEXT;

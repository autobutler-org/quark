-- What kinds of media a photo or video is, for the Media types views in
-- Photos (#4178): a bit set of photoutil.MediaKind, worked out by
-- photoutil.MediaKinds from the file's name, type, headers and, for a video,
-- its frame rate. Nothing is read from the pixels. Like projection it is
-- derived from the file and dropped with its row when the file moves or goes:
-- NULL until the file has been read. A video gains a row of its own, with no
-- hashes, to hold its kinds.
ALTER TABLE photo_hashes ADD COLUMN media_kinds INTEGER;

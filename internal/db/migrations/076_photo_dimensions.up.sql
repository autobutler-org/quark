-- A photo's or video's upright width and height in pixels, for the
-- dimensions and aspect-ratio rule of a rule-based collection (#4540). Read
-- from the headers in the same pass as media_kinds (#4178), with the EXIF
-- orientation or the video's rotation applied, never from the pixels. NULL
-- until the file has been read; 0 when it was read and its headers give no
-- size. Like media_kinds it goes with its row when the file moves or goes.
ALTER TABLE photo_hashes ADD COLUMN width BIGINT;
ALTER TABLE photo_hashes ADD COLUMN height BIGINT;

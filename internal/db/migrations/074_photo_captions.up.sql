-- cspell:ignore IPTC
-- Photo captions (#4176): a sentence about a photo, shown in the viewer and
-- found by Photos search. A caption belongs to the photo, not to an account:
-- everyone who can open the photo sees it, and changing it needs write access.
-- The file itself is never changed.
--
-- photo_captions holds what someone typed in Quark, keyed like
-- photo_rotations. A row is never empty: clearing a caption deletes it.
CREATE TABLE photo_captions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path TEXT NOT NULL,
    caption TEXT NOT NULL,
    updated_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    UNIQUE (device_serial, rel_path)
);

-- The caption the file already carries (XMP dc:description, IPTC
-- Caption-Abstract or EXIF ImageDescription), read by the background index
-- pass so search never opens a file. It is derived from the file, like
-- projection: NULL until the file has been read, '' for a photo without one.
-- A typed caption in photo_captions overrides it.
ALTER TABLE photo_hashes ADD COLUMN embedded_caption TEXT;

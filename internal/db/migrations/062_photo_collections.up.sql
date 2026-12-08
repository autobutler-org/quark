-- Rule-based collections (#3570). A collection is a photo album whose photos
-- are chosen by rules over what Quark already knows about each file (where it
-- is, its name and type, its dates, whether it is a favorite) rather than
-- picked by hand. rules is the JSON pkg/util/collectionutil reads, NULL for an
-- ordinary album. A collection holds no photo_album_items: its members are
-- worked out each time it is listed, so no file is copied or moved.
ALTER TABLE photo_albums ADD COLUMN rules TEXT;

-- The photos the account took out of a collection by hand, which its rules
-- would otherwise keep. Deleting the album deletes them.
CREATE TABLE photo_album_exclusions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    album_id INTEGER NOT NULL,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path TEXT NOT NULL,
    created_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    FOREIGN KEY (album_id) REFERENCES photo_albums (id) ON DELETE CASCADE,
    UNIQUE (album_id, device_serial, rel_path)
);

CREATE INDEX idx_photo_album_exclusions_path ON photo_album_exclusions (device_serial, rel_path);

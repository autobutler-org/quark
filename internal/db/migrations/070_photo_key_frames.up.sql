-- The frame of a Live Photo's motion an account chose as its key photo
-- (#4159). The photo and its clip are never rewritten: the row holds the
-- frame's time in the clip and the JPEG a client rendered of it, which the
-- thumbnails are cut from. A choice made by someone who can write the photo
-- is shared, the one everyone else sees; a choice made with read access
-- alone is that account's own. offset_ms NULL is a choice of the camera's
-- still, so a reader can keep the original when a writer picked a frame.
CREATE TABLE photo_key_frames (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id       INTEGER NOT NULL,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    offset_ms     INTEGER,
    shared        BOOLEAN NOT NULL DEFAULT 0,
    version       TEXT NOT NULL,
    image         BLOB,
    updated_at    DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    UNIQUE (user_id, device_serial, rel_path)
);

CREATE INDEX idx_photo_key_frames_path ON photo_key_frames (device_serial, rel_path);

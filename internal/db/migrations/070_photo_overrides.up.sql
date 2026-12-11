-- photo_overrides holds what a person corrected about a photo without
-- touching its file (#4174): today the capture date and the time zone it was
-- taken in. The camera's own date stays in photo_hashes.taken_at, read from
-- the file, so reverting is deleting the row. Keyed by path like
-- photo_rotations, a move carries the row and a delete drops it.
CREATE TABLE photo_overrides (
    device_serial        TEXT NOT NULL DEFAULT '',
    rel_path             TEXT NOT NULL,
    taken_at             DATETIME,
    taken_offset_minutes INTEGER,
    updated_at           DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    PRIMARY KEY (device_serial, rel_path)
);

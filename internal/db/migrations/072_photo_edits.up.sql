-- Corrections to what a photo's own file says, kept beside the photo record
-- so the file is never touched (#4175, docs/design/photo-metadata-edits.md).
-- One row per edited photo, keyed like photo_rotations: an edit describes the
-- photo, not an account, so everyone who can see the photo sees it.
--
-- location_state is NULL for no location edit, 'set' for a photo placed at
-- latitude and longitude, or 'removed' for one whose location was taken away
-- though its EXIF still holds GPS. The capture date edit (#4174) adds its
-- columns here, and a row with no edit left is deleted.
CREATE TABLE photo_edits (
    device_serial  TEXT NOT NULL DEFAULT '',
    rel_path       TEXT NOT NULL,
    location_state TEXT CHECK (location_state IN ('set', 'removed')),
    latitude       REAL,
    longitude      REAL,
    updated_at     DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    -- The account that made the last edit, NULL once it is deleted.
    updated_by     INTEGER REFERENCES users (id) ON DELETE SET NULL,
    PRIMARY KEY (device_serial, rel_path)
);

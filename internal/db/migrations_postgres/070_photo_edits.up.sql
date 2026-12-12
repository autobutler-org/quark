-- The PostgreSQL half of 070_photo_edits: corrections to what a photo's own
-- file says, kept beside the photo record (#4175).
CREATE TABLE photo_edits (
    device_serial  TEXT NOT NULL DEFAULT '',
    rel_path       TEXT NOT NULL,
    location_state TEXT CHECK (location_state IN ('set', 'removed')),
    latitude       DOUBLE PRECISION,
    longitude      DOUBLE PRECISION,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by     BIGINT REFERENCES users (id) ON DELETE SET NULL,
    PRIMARY KEY (device_serial, rel_path)
);

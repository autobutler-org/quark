-- The PostgreSQL half of 070_photo_overrides: what a person corrected about a
-- photo without touching its file (#4174), the capture date and its time zone.
CREATE TABLE photo_overrides (
    device_serial        TEXT NOT NULL DEFAULT '',
    rel_path             TEXT NOT NULL,
    taken_at             TIMESTAMPTZ,
    taken_offset_minutes BIGINT,
    updated_at           TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (device_serial, rel_path)
);

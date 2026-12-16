-- Reading state (#4847): where each account is in each book, so any device
-- can resume it and the library can show progress. One row per account and
-- book file, keyed like playback_state. No row means the book is unread; a
-- row with finished false means it is being read. internal/reading owns the
-- rows, and they follow a moved file and go with a deleted one.
--
-- locator is opaque to the server: each reader (EPUB, PDF, comics) stores its
-- own form of a place in it. progress is 0 to 1. device_name is the name the
-- saving client gave itself, so another device can say where the place came
-- from. Deleting an account deletes its rows.
CREATE TABLE reading_state (
    user_id       BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    locator       TEXT NOT NULL DEFAULT '',
    progress      DOUBLE PRECISION NOT NULL DEFAULT 0,
    finished      BOOLEAN NOT NULL DEFAULT FALSE,
    device_name   TEXT NOT NULL DEFAULT '',
    started_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    finished_at   TIMESTAMPTZ,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, device_serial, rel_path)
);

-- The recent list and the library's recent sort read an account's rows by
-- last read.
CREATE INDEX idx_reading_state_recent ON reading_state (user_id, updated_at DESC);

-- A move or delete matches every account's rows by path.
CREATE INDEX idx_reading_state_path ON reading_state (device_serial, rel_path);

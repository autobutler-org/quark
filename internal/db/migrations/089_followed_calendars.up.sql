-- Followed calendars (#4882): a calendar someone else keeps, read from its
-- link on a schedule. The household's own calendar keeps url = ''; a
-- followed one carries its address, which may hold a secret and is never
-- logged. added_by is the account that followed it, which the per-account
-- limit counts. etag and last_modified are the conditional headers the
-- server last gave; next_fetch_at is when the worker reads it again.
ALTER TABLE calendars
    ADD COLUMN url TEXT NOT NULL DEFAULT '',
    ADD COLUMN added_by BIGINT REFERENCES users (id) ON DELETE SET NULL,
    ADD COLUMN color_index BIGINT NOT NULL DEFAULT 0 CHECK (color_index IN (0, 1, 2, 3, 4, 5)),
    ADD COLUMN etag TEXT NOT NULL DEFAULT '',
    ADD COLUMN last_modified TEXT NOT NULL DEFAULT '',
    ADD COLUMN last_fetched_at TIMESTAMPTZ,
    ADD COLUMN next_fetch_at TIMESTAMPTZ,
    ADD COLUMN last_error TEXT NOT NULL DEFAULT '',
    ADD COLUMN consecutive_failures BIGINT NOT NULL DEFAULT 0;

ALTER TABLE calendars
    ADD CONSTRAINT calendars_followed_not_default CHECK (url = '' OR is_default = 0);

CREATE UNIQUE INDEX idx_calendars_url ON calendars (url)
WHERE
    url <> '';

CREATE INDEX idx_calendars_added_by ON calendars (added_by);

CREATE INDEX idx_calendars_next_fetch ON calendars (next_fetch_at)
WHERE
    url <> '';

-- An event's own id in the file it came from, empty for an event made in
-- Quark. A refresh matches on it, so it is unique within a calendar.
ALTER TABLE calendar_events
    ADD COLUMN external_uid TEXT NOT NULL DEFAULT '';

CREATE UNIQUE INDEX idx_calendar_events_external_uid ON calendar_events (calendar_id, external_uid)
WHERE
    external_uid <> '';

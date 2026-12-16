DROP INDEX IF EXISTS idx_calendar_events_external_uid;

ALTER TABLE calendar_events DROP COLUMN external_uid;

-- Followed calendars and their events go with the columns that describe them.
DELETE FROM calendars
WHERE
    url <> '';

DROP INDEX IF EXISTS idx_calendars_next_fetch;

DROP INDEX IF EXISTS idx_calendars_added_by;

DROP INDEX IF EXISTS idx_calendars_url;

ALTER TABLE calendars
    DROP CONSTRAINT calendars_followed_not_default,
    DROP COLUMN consecutive_failures,
    DROP COLUMN last_error,
    DROP COLUMN next_fetch_at,
    DROP COLUMN last_fetched_at,
    DROP COLUMN last_modified,
    DROP COLUMN etag,
    DROP COLUMN color_index,
    DROP COLUMN added_by,
    DROP COLUMN url;

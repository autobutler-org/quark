DROP INDEX IF EXISTS idx_calendar_events_deleted_at;

DROP INDEX IF EXISTS idx_calendar_events_external_uid;

DELETE FROM calendar_events
WHERE
    deleted_at IS NOT NULL;

ALTER TABLE calendar_events
    DROP COLUMN deleted_by,
    DROP COLUMN deleted_at;

CREATE UNIQUE INDEX idx_calendar_events_external_uid ON calendar_events (calendar_id, external_uid)
WHERE
    external_uid <> '';

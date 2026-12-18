-- Soft-deleted calendar events (#4828). A deleted event stays in the table
-- for 30 days with who deleted it and when, invisible to every normal read,
-- so it can be undone or restored from Recently deleted before the periodic
-- purge removes it for good. Deleting an account clears deleted_by and leaves
-- the deleted event.
ALTER TABLE calendar_events
    ADD COLUMN deleted_at TIMESTAMPTZ,
    ADD COLUMN deleted_by BIGINT REFERENCES users (id) ON DELETE SET NULL;

CREATE INDEX idx_calendar_events_deleted_at ON calendar_events (deleted_at DESC)
WHERE
    deleted_at IS NOT NULL;

-- An iCalendar import treats a soft-deleted event as absent, so re-importing
-- the file creates a new row with the same external_uid. Keep uniqueness over
-- live events only.
DROP INDEX idx_calendar_events_external_uid;

CREATE UNIQUE INDEX idx_calendar_events_external_uid ON calendar_events (calendar_id, external_uid)
WHERE
    external_uid <> ''
    AND deleted_at IS NULL;

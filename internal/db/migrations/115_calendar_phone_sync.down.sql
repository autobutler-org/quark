DROP INDEX IF EXISTS idx_calendar_sync_tombstones_recorded_at;
DROP INDEX IF EXISTS idx_calendar_sync_tombstones_version;
DROP TABLE IF EXISTS calendar_sync_tombstones;

DROP INDEX IF EXISTS idx_calendar_events_sync_version;
ALTER TABLE calendar_events DROP COLUMN IF EXISTS sync_version;
DROP SEQUENCE IF EXISTS calendar_events_sync_version_seq;

DROP INDEX IF EXISTS idx_feed_notification_batches_user_active;

DROP TABLE IF EXISTS feed_notification_batches;

ALTER TABLE feeds
    DROP COLUMN IF EXISTS dedupe_anomaly,
    DROP COLUMN IF EXISTS notify_mode;

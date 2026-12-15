DROP INDEX IF EXISTS idx_feed_entries_feed_order;

DROP INDEX IF EXISTS idx_feed_entries_feed_content_hash;

DROP TABLE IF EXISTS feed_entry_images;

DROP TABLE IF EXISTS feed_entry_states;

DROP INDEX IF EXISTS idx_feeds_next_fetch_at;

ALTER TABLE feeds
    DROP COLUMN IF EXISTS failing,
    DROP COLUMN IF EXISTS next_fetch_at;

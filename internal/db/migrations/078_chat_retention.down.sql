DELETE FROM chat_channel_events WHERE kind = 'retention_set';
ALTER TABLE chat_channel_events DROP CONSTRAINT chat_channel_events_kind_check;
ALTER TABLE chat_channel_events ADD CONSTRAINT chat_channel_events_kind_check
CHECK (kind IN ('member_set', 'member_removed', 'key_created'));
DROP INDEX IF EXISTS idx_chat_messages_live_created;
ALTER TABLE chat_channels DROP COLUMN retention_days;

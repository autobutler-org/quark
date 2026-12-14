-- A channel's auto-delete period in days (#4361): the hourly sweep deletes
-- every live message there older than that, through the normal delete path.
-- NULL keeps messages forever, which every existing channel stays on.
ALTER TABLE chat_channels ADD COLUMN retention_days BIGINT;

-- The sweep reads a channel's oldest live messages.
CREATE INDEX idx_chat_messages_live_created ON chat_messages (channel_id, created_at)
WHERE
    deleted_at IS NULL;

-- A change to the period is a retention_set system line in the channel.
ALTER TABLE chat_channel_events DROP CONSTRAINT chat_channel_events_kind_check;
ALTER TABLE chat_channel_events ADD CONSTRAINT chat_channel_events_kind_check
CHECK (kind IN ('member_set', 'member_removed', 'key_created', 'retention_set'));

-- Slow mode (#4434): how many seconds each member of a channel waits between
-- two posts there, or 0 when it is off. The Quark enforces it from the
-- created_at of the poster's previous message, which it already holds, so
-- nothing else is stored.
ALTER TABLE chat_channels ADD COLUMN slow_mode_seconds INTEGER NOT NULL DEFAULT 0;

-- The poster's previous message in the channel, which slow mode reads on
-- every post there.
CREATE INDEX idx_chat_messages_author ON chat_messages (channel_id, author_id, id);

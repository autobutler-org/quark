-- The PostgreSQL half of 056_chat_slow_mode: a channel's slow mode in
-- seconds, 0 when off (#4434).
ALTER TABLE chat_channels ADD COLUMN slow_mode_seconds BIGINT NOT NULL DEFAULT 0;

-- The poster's previous message in the channel, which slow mode reads on
-- every post there.
CREATE INDEX idx_chat_messages_author ON chat_messages (channel_id, author_id, id);

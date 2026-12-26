-- Local system notices in chat (#3566, #5550): server-originated household
-- status notices stored outside chat_messages, never end-to-end encrypted,
-- and readable only by holders of read_messages on the target channel.
CREATE TABLE chat_system_notices (
    id BIGSERIAL PRIMARY KEY,
    channel_id BIGINT NOT NULL REFERENCES chat_channels(id) ON DELETE CASCADE,
    category TEXT NOT NULL CHECK (category IN ('backup', 'updates', 'sharing', 'calendar')),
    dedupe_key TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX idx_chat_system_notices_channel_id
    ON chat_system_notices (channel_id, id DESC);

CREATE INDEX idx_chat_system_notices_dedupe
    ON chat_system_notices (category, dedupe_key, created_at DESC);

-- Chat pinned messages (#5497): each channel's shared list of up to 25
-- standing messages. A row names the channel, the message, who pinned it,
-- and when; the message's ciphertext stays sealed as its author's client
-- wrote it, so the Quark stores zero plaintext.
CREATE TABLE chat_pinned_messages (
    channel_id BIGINT NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
    message_id BIGINT NOT NULL REFERENCES chat_messages (id) ON DELETE CASCADE,
    pinned_by  BIGINT REFERENCES users (id) ON DELETE SET NULL,
    pinned_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (channel_id, message_id)
);

CREATE INDEX idx_chat_pinned_messages_channel_order
    ON chat_pinned_messages (channel_id, pinned_at DESC, message_id DESC);

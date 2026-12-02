-- The PostgreSQL half of 057_chat_hidden_history: a channel that hides its
-- earlier messages from new members, and the first key version each of its
-- members may hold (#4426).
ALTER TABLE chat_channels ADD COLUMN hide_history BIGINT NOT NULL DEFAULT 0;

CREATE TABLE chat_channel_joins (
    channel_id    BIGINT NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
    user_id       BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    first_version BIGINT NOT NULL,
    PRIMARY KEY (channel_id, user_id)
);

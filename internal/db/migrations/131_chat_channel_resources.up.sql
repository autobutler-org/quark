-- Chat channel resources (#5537): each channel's shared list of up to 25
-- standing household items (docs, sheets, folders, files, photo albums).
-- Each resource's reference and display label stay sealed on the client
-- under a channel key version, so the Quark stores zero plaintext paths or
-- titles, and Files/Photos access is enforced independently at open time.
CREATE TABLE chat_channel_resources (
    id              BIGSERIAL PRIMARY KEY,
    channel_id      BIGINT NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
    added_by        BIGINT REFERENCES users (id) ON DELETE SET NULL,
    key_version     BIGINT NOT NULL CHECK (key_version >= 1),
    ciphertext      BYTEA NOT NULL,
    nonce           BYTEA NOT NULL,
    signature       BYTEA,
    signing_pub_key BYTEA,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    FOREIGN KEY (channel_id, key_version) REFERENCES chat_channel_keys (channel_id, version) ON DELETE CASCADE,
    UNIQUE (channel_id, key_version, nonce)
);

CREATE INDEX idx_chat_channel_resources_channel_order
    ON chat_channel_resources (channel_id, created_at DESC, id DESC);

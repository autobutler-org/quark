-- Zero-knowledge iOS APNs push tokens (#5523).
-- Each row maps a signed-in user's device to an APNs device token and stores
-- only the SHA-256 hash of a narrow, read-only wake secret used by the iOS
-- NotificationServiceExtension to call GET /api/v0/push/wake-summary.
CREATE TABLE push_tokens (
    id              BIGSERIAL PRIMARY KEY,
    user_id         BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    device_id       TEXT NOT NULL,
    platform        TEXT NOT NULL CHECK (platform IN ('ios')),
    token           TEXT NOT NULL,
    sandbox         BOOLEAN NOT NULL DEFAULT FALSE,
    wake_token_hash TEXT NOT NULL UNIQUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (user_id, device_id),
    UNIQUE (platform, token)
);

CREATE INDEX idx_push_tokens_user_id ON push_tokens (user_id);

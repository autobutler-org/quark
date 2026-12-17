-- Per-account TOTP two-factor authentication (#1341). Stores the AES-256-GCM
-- sealed Base32 secret, enrollment state, and the highest verified 30-second
-- time step for atomic replay prevention. Deleted with the account.
CREATE TABLE user_totp (
    user_id           BIGINT PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    secret_ciphertext BYTEA NOT NULL,
    enabled           BOOLEAN NOT NULL DEFAULT FALSE,
    last_used_step    BIGINT NOT NULL DEFAULT -1,
    created_at        TIMESTAMPTZ NOT NULL,
    enabled_at        TIMESTAMPTZ
);

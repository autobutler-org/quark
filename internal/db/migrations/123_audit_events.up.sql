-- Audit log (#5416, design in docs/design/admin-access-to-accounts.md): one
-- append-only row per administrative or cross-account action, read by the
-- account it affected and by admins. Usernames are snapshots, so a row still
-- reads correctly after the account is deleted or renamed.
CREATE TABLE audit_events (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    actor_user_id BIGINT REFERENCES users (id) ON DELETE SET NULL,
    actor_username TEXT NOT NULL,
    target_user_id BIGINT REFERENCES users (id) ON DELETE SET NULL,
    target_username TEXT NOT NULL DEFAULT '',
    action TEXT NOT NULL CHECK (action <> ''),
    scope TEXT NOT NULL DEFAULT '',
    reason TEXT NOT NULL DEFAULT '' CHECK (char_length(reason) <= 500),
    metadata_json JSONB NOT NULL DEFAULT '{}'::JSONB
);

CREATE INDEX idx_audit_events_target ON audit_events (target_user_id, id DESC);

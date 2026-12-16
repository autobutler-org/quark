-- Calendar link keys (#4872): the key in the link another calendar app
-- subscribes to. It opens GET /calendar/ical and nothing else, does not depend
-- on any session, and its owner can turn it off or replace it. One per
-- account. The key is "<selector>.<secret>": the selector finds the row, and
-- only the SHA-256 of the secret is stored, compared in constant time.
--
-- A row whose selector is NULL holds no key. Only this migration writes one:
-- every account that existed before it may have handed out the old link,
-- which carried a session token and stops working now, so Sync tells that
-- account its link changed until it makes the new one.
CREATE TABLE calendar_link_keys (
    user_id BIGINT PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    selector TEXT UNIQUE,
    secret_hash BYTEA,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_used_at TIMESTAMPTZ,
    CHECK ((selector IS NULL) = (secret_hash IS NULL))
);

INSERT INTO calendar_link_keys (user_id) SELECT id FROM users;

-- Audit log reads (#5448): the newest audit event each account has looked at
-- in Account activity, and in the admin Activity log. A bell notice counts
-- the events after it, so it clears once the account has looked. An account
-- with no row has looked at nothing.
CREATE TABLE audit_event_reads (
    user_id BIGINT PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    account_seen_id BIGINT NOT NULL DEFAULT 0,
    household_seen_id BIGINT NOT NULL DEFAULT 0
);

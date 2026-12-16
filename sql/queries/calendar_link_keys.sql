-- name: GetCalendarLinkKey :one
-- The account's calendar link key, for Sync (#4872). No row means the account
-- never had a link; a row with a NULL selector is one whose old link stopped
-- working when keys arrived.
SELECT user_id, CAST(selector IS NOT NULL AS BOOLEAN) AS enabled, created_at, last_used_at
FROM calendar_link_keys
WHERE user_id = sqlc.arg(user_id);

-- name: SetCalendarLinkKey :exec
-- Makes or replaces the account's key; the old one stops at once.
INSERT INTO calendar_link_keys (user_id, selector, secret_hash, created_at, last_used_at)
VALUES (sqlc.arg(user_id), CAST(sqlc.arg(selector) AS TEXT), CAST(sqlc.arg(secret_hash) AS BYTEA), CURRENT_TIMESTAMP, NULL)
ON CONFLICT (user_id) DO UPDATE SET
    selector = excluded.selector,
    secret_hash = excluded.secret_hash,
    created_at = excluded.created_at,
    last_used_at = NULL;

-- name: DeleteCalendarLinkKey :exec
DELETE FROM calendar_link_keys WHERE user_id = sqlc.arg(user_id);

-- name: GetCalendarLinkKeyBySelector :one
-- The key a link names, and its account, when that account is active: a
-- disabled account's link stops, and a deleted one's row is gone with it.
SELECT k.user_id, k.secret_hash, k.last_used_at, u.username
FROM calendar_link_keys k
JOIN users u ON u.id = k.user_id
WHERE k.selector = CAST(sqlc.arg(selector) AS TEXT) AND u.status = 'active';

-- name: TouchCalendarLinkKey :exec
-- Records a read, for Sync's "Last read". The selector guards against a key
-- replaced since it was checked.
UPDATE calendar_link_keys SET last_used_at = CAST(sqlc.arg(last_used_at) AS TIMESTAMPTZ)
WHERE user_id = sqlc.arg(user_id) AND selector = CAST(sqlc.arg(selector) AS TEXT);

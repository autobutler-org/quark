-- name: ListUserAppGrants :many
SELECT app_id
FROM user_app_grants
WHERE user_id = sqlc.arg(user_id)
ORDER BY app_id;

-- name: ListAllUserAppGrants :many
SELECT user_id, app_id
FROM user_app_grants
ORDER BY user_id, app_id;

-- name: InsertUserAppGrant :exec
INSERT INTO user_app_grants (user_id, app_id)
VALUES (sqlc.arg(user_id), sqlc.arg(app_id))
ON CONFLICT (user_id, app_id) DO NOTHING;

-- name: DeleteUserAppGrants :exec
DELETE FROM user_app_grants
WHERE user_id = sqlc.arg(user_id);

-- name: SetUserAppsCustomized :exec
-- Whether the account keeps its own apps or follows the default (#5132).
UPDATE users
SET apps_customized = sqlc.arg(apps_customized)
WHERE id = sqlc.arg(id);

-- name: DeleteDefaultAppGrants :exec
-- Clears the grants of every account that follows the default apps, before
-- GrantDefaultApps writes the new default in (#5132). A pending request holds
-- no grant: approval gives it its apps.
DELETE FROM user_app_grants
WHERE user_id IN (SELECT id FROM users WHERE NOT apps_customized AND status <> 'pending');

-- name: GrantDefaultApps :exec
-- Grants apps, a JSON array of app ids, to every account that follows the
-- default apps (#5132), leaving out pending requests, which approval grants.
INSERT INTO user_app_grants (user_id, app_id)
SELECT u.id, a.app_id
FROM users AS u
CROSS JOIN jsonb_array_elements_text(CAST(CAST(sqlc.arg(apps) AS TEXT) AS JSONB)) AS a(app_id)
WHERE NOT u.apps_customized AND u.status <> 'pending'
ON CONFLICT (user_id, app_id) DO NOTHING;

-- LockAppGrants serializes every write of user_app_grants and
-- users.apps_customized until the transaction ends (#5132). Every writer runs
-- it first. Without it, at READ COMMITTED, a default change and a change to one
-- account interleave: the account's rewrite cannot see the default's new rows,
-- and ends up customized and holding them as well, or a new account reads a
-- default that changes before it commits.
-- name: LockAppGrants :exec
SELECT pg_advisory_xact_lock(hashtext(current_schema() || ':user_app_grants'));

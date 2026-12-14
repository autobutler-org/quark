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

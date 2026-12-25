-- name: DeleteConflictingPushToken :exec
-- Transfers ownership of a device's APNs token if another account or device ID
-- previously registered it, so signing out of Alice and into Bob never wakes Alice.
DELETE FROM push_tokens
WHERE platform = sqlc.arg(platform)
  AND token = sqlc.arg(token)
  AND (user_id <> sqlc.arg(user_id) OR device_id <> sqlc.arg(device_id));

-- name: UpsertPushToken :one
INSERT INTO push_tokens (user_id, device_id, platform, token, sandbox, wake_token_hash, updated_at)
VALUES (
    sqlc.arg(user_id),
    sqlc.arg(device_id),
    sqlc.arg(platform),
    sqlc.arg(token),
    sqlc.arg(sandbox),
    sqlc.arg(wake_token_hash),
    NOW()
)
ON CONFLICT (user_id, device_id) DO UPDATE SET
    platform        = EXCLUDED.platform,
    token           = EXCLUDED.token,
    sandbox         = EXCLUDED.sandbox,
    wake_token_hash = EXCLUDED.wake_token_hash,
    updated_at      = NOW()
RETURNING *;

-- name: DeletePushTokenForDevice :execrows
DELETE FROM push_tokens
WHERE user_id = sqlc.arg(user_id)
  AND device_id = sqlc.arg(device_id);

-- name: DeletePushTokenByValue :execrows
DELETE FROM push_tokens
WHERE platform = sqlc.arg(platform)
  AND token = sqlc.arg(token);

-- name: ListPushTokensForUser :many
SELECT *
FROM push_tokens
WHERE user_id = sqlc.arg(user_id)
ORDER BY updated_at DESC;

-- name: CountPushTokensForUser :one
SELECT COUNT(*)
FROM push_tokens
WHERE user_id = sqlc.arg(user_id);

-- name: GetPushTokenByWakeHash :one
SELECT *
FROM push_tokens
WHERE wake_token_hash = sqlc.arg(wake_token_hash)
LIMIT 1;

-- name: GetChatMessageAuthorID :one
-- Resolves the real author_id for a chat message (including anonymous channels)
-- so the push wake dispatcher never wakes the sender's own phone.
SELECT author_id
FROM chat_messages
WHERE id = sqlc.arg(id)
LIMIT 1;

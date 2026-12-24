-- Per-device scoped app passwords (#4921). Shared across third-party protocols
-- (books:opds, and later WebDAV and OpenSubsonic).

-- name: CreateDevicePassword :one
INSERT INTO device_passwords (user_id, label, scope, prefix, salt, secret_hash, sealed_secret, koreader_verifiers)
VALUES (
    sqlc.arg(user_id),
    sqlc.arg(label),
    sqlc.arg(scope),
    sqlc.arg(prefix),
    sqlc.arg(salt),
    sqlc.arg(secret_hash),
    sqlc.arg(sealed_secret),
    sqlc.arg(koreader_verifiers)
)
RETURNING id, user_id, label, scope, prefix, created_at, last_used_at;

-- name: CountActiveDevicePasswords :one
SELECT CAST(COUNT(*) AS BIGINT)
FROM device_passwords
WHERE user_id = sqlc.arg(user_id)
    AND revoked_at IS NULL;

-- name: ListActiveDevicePasswords :many
SELECT id, user_id, label, scope, prefix, created_at, last_used_at
FROM device_passwords
WHERE user_id = sqlc.arg(user_id)
    AND revoked_at IS NULL
    AND (
        CAST(sqlc.arg(scope) AS TEXT) = ''
        OR position(',' || CAST(sqlc.arg(scope) AS TEXT) || ',' in ',' || scope || ',') > 0
    )
ORDER BY created_at DESC, id DESC;

-- ListDevicePasswordsForAuth returns active rows and recently-revoked rows
-- (within the revoked grace window) for username and scope so authentication
-- can verify in constant time and recognize a recently-revoked credential
-- without tripping lockout guards.
-- name: ListDevicePasswordsForAuth :many
SELECT
    device_passwords.id,
    device_passwords.user_id,
    device_passwords.label,
    users.username,
    users.status,
    device_passwords.salt,
    device_passwords.secret_hash,
    device_passwords.sealed_secret,
    device_passwords.koreader_verifiers,
    device_passwords.last_used_at,
    device_passwords.revoked_at
FROM device_passwords
JOIN users ON users.id = device_passwords.user_id
WHERE LOWER(users.username) = LOWER(CAST(sqlc.arg(username) AS TEXT))
    AND position(',' || CAST(sqlc.arg(scope) AS TEXT) || ',' in ',' || device_passwords.scope || ',') > 0
    AND (
        device_passwords.revoked_at IS NULL
        OR device_passwords.revoked_at >= sqlc.arg(revoked_since)
    )
ORDER BY device_passwords.id;

-- ListDevicePasswordsByPrefixForAuth returns active and recently-revoked rows
-- matching a scope and 4-character secret prefix for API-key authentication
-- (OpenSubsonic apiKeyAuthentication, #3003).
-- name: ListDevicePasswordsByPrefixForAuth :many
SELECT
    device_passwords.id,
    device_passwords.user_id,
    users.username,
    users.status,
    device_passwords.salt,
    device_passwords.secret_hash,
    device_passwords.last_used_at,
    device_passwords.revoked_at
FROM device_passwords
JOIN users ON users.id = device_passwords.user_id
WHERE device_passwords.scope = CAST(sqlc.arg(scope) AS TEXT)
    AND device_passwords.prefix = CAST(sqlc.arg(prefix) AS TEXT)
    AND (
        device_passwords.revoked_at IS NULL
        OR device_passwords.revoked_at >= sqlc.arg(revoked_since)
    )
ORDER BY device_passwords.id;

-- name: TouchDevicePassword :exec
UPDATE device_passwords
SET last_used_at = sqlc.arg(last_used_at)
WHERE id = sqlc.arg(id)
    AND revoked_at IS NULL;

-- name: RevokeDevicePassword :execrows
UPDATE device_passwords
SET revoked_at = sqlc.arg(revoked_at)
WHERE id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id)
    AND revoked_at IS NULL;

-- name: RevokeUserDevicePasswords :execrows
UPDATE device_passwords
SET revoked_at = sqlc.arg(revoked_at)
WHERE user_id = sqlc.arg(user_id)
    AND revoked_at IS NULL
    AND (
        CAST(sqlc.arg(scope) AS TEXT) = ''
        OR position(',' || CAST(sqlc.arg(scope) AS TEXT) || ',' in ',' || scope || ',') > 0
    );

-- name: PurgeRevokedDevicePasswords :exec
DELETE FROM device_passwords
WHERE revoked_at IS NOT NULL
    AND revoked_at < sqlc.arg(cutoff);

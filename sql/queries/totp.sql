-- Per-account TOTP two-factor authentication (#1341). Every query is scoped to
-- a single user_id so no account can read or mutate another account's TOTP row.

-- GetUserTotp returns an account's TOTP configuration row, whether pending or
-- enabled.
-- name: GetUserTotp :one
SELECT
    *
FROM
    user_totp
WHERE
    user_id = sqlc.arg(user_id);

-- UpsertPendingUserTotp inserts or replaces a pending (not yet enabled) TOTP
-- secret for an account. If TOTP is already enabled, the conflict guard refuses
-- the overwrite and returns no rows so setup cannot clobber an active factor.
-- name: UpsertPendingUserTotp :one
INSERT INTO
    user_totp (user_id, secret_ciphertext, enabled, last_used_step, created_at, enabled_at)
VALUES
    (sqlc.arg(user_id), sqlc.arg(secret_ciphertext), FALSE, -1, sqlc.arg(created_at), NULL)
ON CONFLICT (user_id) DO UPDATE SET
    secret_ciphertext = excluded.secret_ciphertext,
    enabled = FALSE,
    last_used_step = -1,
    created_at = excluded.created_at,
    enabled_at = NULL
WHERE
    NOT user_totp.enabled
RETURNING
    *;

-- EnableUserTotp activates a pending TOTP enrollment atomically, recording the
-- verified step so the enrollment code itself cannot be replayed immediately.
-- name: EnableUserTotp :one
UPDATE user_totp
SET
    enabled = TRUE,
    last_used_step = sqlc.arg(last_used_step),
    enabled_at = sqlc.arg(enabled_at)
WHERE
    user_id = sqlc.arg(user_id)
    AND NOT enabled
RETURNING
    *;

-- ConsumeTotpStep advances last_used_step atomically for an enabled TOTP row
-- only when the new step is strictly greater than the previously consumed step.
-- Returning 0 rows indicates either TOTP is not enabled or the code's step was
-- already used (replay).
-- name: ConsumeTotpStep :execrows
UPDATE user_totp
SET
    last_used_step = sqlc.arg(step)
WHERE
    user_id = sqlc.arg(user_id)
    AND enabled = TRUE
    AND last_used_step < sqlc.arg(step);

-- DeleteUserTotp removes an account's TOTP configuration (disable or recovery).
-- name: DeleteUserTotp :execrows
DELETE FROM user_totp
WHERE
    user_id = sqlc.arg(user_id);

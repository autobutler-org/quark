-- Pending display sign-in codes (S16) and phone connect codes (S17) shared
-- across instances (#2967). Only SHA-256 hex digests of codes and poll tokens
-- are persisted.

-- LockAuthPendingCodes serializes creation per kind so the pending cap holds
-- across concurrent instances.
-- name: LockAuthPendingCodes :exec
SELECT pg_advisory_xact_lock(
    hashtext(current_schema() || ':auth_pending_codes'),
    hashtext(CAST(sqlc.arg(kind) AS TEXT))
);

-- DeleteExpiredAuthPendingCodes removes expired codes of one kind.
-- name: DeleteExpiredAuthPendingCodes :exec
DELETE FROM auth_pending_codes
WHERE
    kind = sqlc.arg(kind)
    AND expires_at <= sqlc.arg(now);

-- CountAuthPendingCodes counts active pending codes of one kind.
-- name: CountAuthPendingCodes :one
SELECT CAST(COUNT(*) AS BIGINT) AS count
FROM auth_pending_codes
WHERE kind = sqlc.arg(kind);

-- InsertAuthPendingCode records a pending display sign-in or connect code.
-- name: InsertAuthPendingCode :exec
INSERT INTO auth_pending_codes (
    poll_hash, kind, code_hash, approved_by, unlock, session_id, expires_at
) VALUES (
    sqlc.arg(poll_hash), sqlc.arg(kind), sqlc.arg(code_hash),
    sqlc.arg(approved_by), sqlc.arg(unlock), sqlc.arg(session_id),
    sqlc.arg(expires_at)
);

-- ApproveAuthPendingCode approves a waiting display code once if its unlock
-- mode matches and it has not expired.
-- name: ApproveAuthPendingCode :one
UPDATE auth_pending_codes
SET approved_by = sqlc.arg(user_id)
WHERE
    kind = sqlc.arg(kind)
    AND code_hash = sqlc.arg(code_hash)
    AND expires_at > sqlc.arg(now)
    AND approved_by = 0
    AND unlock = sqlc.arg(unlock)
RETURNING poll_hash;

-- GetAuthPendingCodeForUpdate locks a pending code row for atomic claim.
-- name: GetAuthPendingCodeForUpdate :one
SELECT poll_hash, kind, code_hash, approved_by, unlock, session_id, expires_at
FROM auth_pending_codes
WHERE
    poll_hash = sqlc.arg(poll_hash)
    AND kind = sqlc.arg(kind)
FOR UPDATE;

-- DeleteAuthPendingCode removes a claimed or expired pending code.
-- name: DeleteAuthPendingCode :exec
DELETE FROM auth_pending_codes
WHERE poll_hash = sqlc.arg(poll_hash);

-- RedeemAuthPendingCode atomically consumes a live connect code and returns
-- the session id that issued it.
-- name: RedeemAuthPendingCode :one
DELETE FROM auth_pending_codes
WHERE
    poll_hash = sqlc.arg(poll_hash)
    AND kind = sqlc.arg(kind)
    AND session_id <> ''
    AND expires_at > sqlc.arg(now)
RETURNING session_id;

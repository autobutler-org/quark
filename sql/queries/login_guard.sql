-- Login lockout records and known sign-in addresses shared across instances
-- (#2967, S8). Keys are SHA-256 hex digests; no plaintext username or IP is
-- persisted.

-- IsLoginGuardKnown reports whether an account/address digest has a live
-- known-address exemption.
-- name: IsLoginGuardKnown :one
SELECT EXISTS (
    SELECT 1
    FROM login_guard_known
    WHERE
        pair_hash = sqlc.arg(pair_hash)
        AND expires_at > sqlc.arg(now)
) AS known;

-- GetLoginGuardRecords returns the lockout records for a pair, IP, and account
-- digest set.
-- name: GetLoginGuardRecords :many
SELECT key_hash, failures, last_failure, locked_until
FROM login_guard_records
WHERE key_hash IN (sqlc.arg(pair_hash), sqlc.arg(ip_hash), sqlc.arg(account_hash))
ORDER BY key_hash ASC;

-- GetLoginGuardRecordForUpdate locks one lockout record for increment.
-- name: GetLoginGuardRecordForUpdate :one
SELECT key_hash, failures, last_failure, locked_until
FROM login_guard_records
WHERE key_hash = sqlc.arg(key_hash)
FOR UPDATE;

-- UpsertLoginGuardRecord stores an updated failure count and lockout deadline.
-- name: UpsertLoginGuardRecord :exec
INSERT INTO login_guard_records (key_hash, failures, last_failure, locked_until)
VALUES (sqlc.arg(key_hash), sqlc.arg(failures), sqlc.arg(last_failure), sqlc.arg(locked_until))
ON CONFLICT (key_hash) DO UPDATE SET
    failures = EXCLUDED.failures,
    last_failure = EXCLUDED.last_failure,
    locked_until = EXCLUDED.locked_until;

-- DeleteLoginGuardRecord clears a pair's failure record after a good sign-in.
-- name: DeleteLoginGuardRecord :exec
DELETE FROM login_guard_records
WHERE key_hash = sqlc.arg(key_hash);

-- UpsertLoginGuardKnown records a known account/address digest with a 30-day
-- expiry.
-- name: UpsertLoginGuardKnown :exec
INSERT INTO login_guard_known (pair_hash, last_seen, expires_at)
VALUES (sqlc.arg(pair_hash), sqlc.arg(last_seen), sqlc.arg(expires_at))
ON CONFLICT (pair_hash) DO UPDATE SET
    last_seen = EXCLUDED.last_seen,
    expires_at = EXCLUDED.expires_at;

-- SweepLoginGuardRecords deletes unlocked records older than the failure reset
-- window.
-- name: SweepLoginGuardRecords :exec
DELETE FROM login_guard_records
WHERE
    locked_until <= sqlc.arg(now)
    AND last_failure < sqlc.arg(cutoff);

-- SweepLoginGuardKnown deletes expired known-address exemptions.
-- name: SweepLoginGuardKnown :exec
DELETE FROM login_guard_known
WHERE expires_at <= sqlc.arg(now);

-- CountLoginGuardRecords returns the total number of failure records stored.
-- name: CountLoginGuardRecords :one
SELECT CAST(COUNT(*) AS BIGINT) AS count
FROM login_guard_records;

-- EvictLoginGuardRecords drops the oldest idle records first, then the lockouts
-- closest to expiring, keeping the failure table bounded under spray attacks.
-- name: EvictLoginGuardRecords :exec
DELETE FROM login_guard_records
WHERE key_hash IN (
    SELECT r.key_hash
    FROM login_guard_records AS r
    ORDER BY
        CASE WHEN r.locked_until > sqlc.arg(now) THEN 1 ELSE 0 END ASC,
        CASE WHEN r.locked_until > sqlc.arg(now) THEN r.locked_until ELSE r.last_failure END ASC
    LIMIT sqlc.arg('limit')
);

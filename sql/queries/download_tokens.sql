-- Single-download tokens shared across instances (#2967, S3).
-- Only the SHA-256 hex digest of each token is stored.

-- SweepDownloadTokens removes tokens that expired unused or sat idle past the
-- idle window with no request in flight.
-- name: SweepDownloadTokens :exec
DELETE FROM download_tokens
WHERE
    (NOT started AND expires_at < sqlc.arg(now))
    OR (started AND in_flight = 0 AND last_seen < sqlc.arg(idle_cutoff));

-- InsertDownloadToken stores a newly issued download token hash.
-- name: InsertDownloadToken :exec
INSERT INTO download_tokens (
    token_hash, user_id, username, file_path, serial, private_unlocked,
    created_at, last_seen, started, in_flight, expires_at
) VALUES (
    sqlc.arg(token_hash), sqlc.arg(user_id), sqlc.arg(username),
    sqlc.arg(file_path), sqlc.arg(serial), sqlc.arg(private_unlocked),
    sqlc.arg(created_at), sqlc.arg(last_seen), FALSE, 0, sqlc.arg(expires_at)
);

-- GetDownloadTokenForUpdate locks a download token row for validation and
-- atomic consume/revocation.
-- name: GetDownloadTokenForUpdate :one
SELECT
    token_hash, user_id, username, file_path, serial, private_unlocked,
    created_at, last_seen, started, in_flight, expires_at
FROM download_tokens
WHERE token_hash = sqlc.arg(token_hash)
FOR UPDATE;

-- MarkDownloadTokenConsumed marks a token started and increments in_flight.
-- name: MarkDownloadTokenConsumed :exec
UPDATE download_tokens
SET
    started = TRUE,
    in_flight = in_flight + 1,
    last_seen = sqlc.arg(now),
    expires_at = sqlc.arg(expires_at)
WHERE token_hash = sqlc.arg(token_hash);

-- ReleaseDownloadToken decrements in_flight and refreshes the idle window.
-- name: ReleaseDownloadToken :exec
UPDATE download_tokens
SET
    in_flight = GREATEST(in_flight - 1, 0),
    last_seen = sqlc.arg(now),
    expires_at = sqlc.arg(expires_at)
WHERE token_hash = sqlc.arg(token_hash);

-- DeleteDownloadToken revokes or ends a download token.
-- name: DeleteDownloadToken :exec
DELETE FROM download_tokens
WHERE token_hash = sqlc.arg(token_hash);

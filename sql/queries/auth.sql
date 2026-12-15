-- name: CreateUser :one
INSERT INTO users (username, password_hash, recovery_phrase_hash, auth_key_hash, auth_salt, recovery_key_hash, recovery_phrase_words)
VALUES (sqlc.arg(username), sqlc.arg(password_hash), sqlc.arg(recovery_phrase_hash), sqlc.arg(auth_key_hash), sqlc.arg(auth_salt), sqlc.arg(recovery_key_hash), sqlc.arg(recovery_phrase_words))
RETURNING *;

-- CreatePendingUser records an account request from the sign-in page (#1908).
-- It cannot sign in until an admin approves it.
-- name: CreatePendingUser :one
INSERT INTO users (username, password_hash, recovery_phrase_hash, auth_key_hash, auth_salt, recovery_key_hash, recovery_phrase_words, status)
VALUES (sqlc.arg(username), sqlc.arg(password_hash), sqlc.arg(recovery_phrase_hash), sqlc.arg(auth_key_hash), sqlc.arg(auth_salt), sqlc.arg(recovery_key_hash), sqlc.arg(recovery_phrase_words), 'pending')
RETURNING *;

-- DeletePendingUser denies an account request. Only a pending row matches, so
-- a request that was already approved is left alone.
-- name: DeletePendingUser :execrows
DELETE FROM users WHERE username = sqlc.arg(username) AND status = 'pending';

-- name: GetUserByUsername :one
SELECT * FROM users WHERE username = sqlc.arg(username) LIMIT 1;

-- name: GetUserByID :one
SELECT * FROM users WHERE id = sqlc.arg(id) LIMIT 1;

-- name: CountUsers :one
SELECT COUNT(*) FROM users;

-- SetUserStatus moves an account from one status to another in one
-- conditional update, so two admins acting at once cannot both succeed.
-- name: SetUserStatus :execrows
UPDATE users
SET status = sqlc.arg(to_status)
WHERE username = sqlc.arg(username) AND status = sqlc.arg(from_status);

-- SetRecoveryKey gives an account the recovery key its client derived from a
-- phrase it generated (#2430), and clears the phrase hash so the old phrase,
-- which the Quark saw, stops recovering the account. recovery_phrase_words is
-- how many words that phrase had, as the client said, 0 when it did not (#3183).
-- name: SetRecoveryKey :exec
UPDATE users
SET recovery_key_hash = sqlc.arg(recovery_key_hash), recovery_phrase_hash = '', recovery_phrase_words = sqlc.arg(recovery_phrase_words)
WHERE id = sqlc.arg(id);

-- SetUserCredentials replaces what an account signs in with: the auth key a
-- recovery sets, and the salt it was derived with (#2430). It clears the
-- password hash, so a password the Quark once saw stops signing in.
-- name: SetUserCredentials :exec
UPDATE users
SET auth_key_hash = sqlc.arg(auth_key_hash), auth_salt = sqlc.arg(auth_salt), password_hash = ''
WHERE id = sqlc.arg(id);

-- UpgradeToAuthKey moves an account from its password to the auth key a
-- sign-in carried beside it (#2430), and clears the password hash in the same
-- write, so the password crosses the wire at most once. Only an account with
-- no auth key matches, so an upgraded account's key is never overwritten.
-- name: UpgradeToAuthKey :execrows
UPDATE users
SET auth_key_hash = sqlc.arg(auth_key_hash), auth_salt = sqlc.arg(auth_salt), password_hash = ''
WHERE id = sqlc.arg(id) AND auth_key_hash = '';

-- RehashAuthKey replaces an auth key hash stored with bcrypt by the SHA-256
-- one of the same key, once that key has verified against it (#2765). Only the
-- hash that was verified matches, so a key changed in the meantime is never
-- overwritten.
-- name: RehashAuthKey :exec
UPDATE users
SET auth_key_hash = sqlc.arg(new_hash)
WHERE id = sqlc.arg(id) AND auth_key_hash = sqlc.arg(old_hash);

-- name: CreateSession :one
INSERT INTO sessions (token, user_id, expires_at, last_used_at)
VALUES (sqlc.arg(token), sqlc.arg(user_id), sqlc.arg(expires_at), sqlc.arg(last_used_at))
RETURNING *;

-- Only an active account's session counts (#1908): a pending account has
-- never been approved, and a disabled one was turned off.
-- name: GetSession :one
SELECT s.*, u.username
FROM sessions s
JOIN users u ON s.user_id = u.id
WHERE s.token = sqlc.arg(token) AND s.expires_at > CURRENT_TIMESTAMP AND u.status = 'active'
LIMIT 1;

-- Slides a session's expiry forward on use (#1647). The new expiry is computed
-- in Go so the cap against created_at stays testable; this only writes it.
-- name: RenewSession :exec
UPDATE sessions
SET expires_at = sqlc.arg(expires_at), last_used_at = sqlc.arg(last_used_at)
WHERE token = sqlc.arg(token);

-- name: DeleteSession :exec
DELETE FROM sessions WHERE token = sqlc.arg(token);

-- name: DeleteExpiredSessions :exec
DELETE FROM sessions WHERE expires_at <= CURRENT_TIMESTAMP;

-- name: DeleteUserSessions :exec
DELETE FROM sessions WHERE user_id = sqlc.arg(user_id);

-- "Sign out everywhere else" (#1663): every session of the user but the one
-- the request came in on.
-- name: DeleteOtherUserSessions :exec
DELETE FROM sessions WHERE user_id = sqlc.arg(user_id) AND token != sqlc.arg(token);

-- name: ListActiveSessionsForUser :many
SELECT token, user_id, expires_at, created_at, last_used_at
FROM sessions
WHERE user_id = sqlc.arg(user_id) AND expires_at > CURRENT_TIMESTAMP
ORDER BY created_at DESC;

-- Deletes one user. sessions.user_id is ON DELETE CASCADE (001_auth) and
-- connections set _foreign_keys=on, so the user's sessions go with the row.
-- name: DeleteUser :exec
DELETE FROM users WHERE id = sqlc.arg(id);

-- ListActiveUsers lists the accounts a file or folder can be shared with
-- (#1911): active ones only, and nothing about them beyond their names.
-- name: ListActiveUsers :many
SELECT id, username FROM users WHERE status = 'active' ORDER BY username;

-- SetUserLandingApp stores an account's preferred landing app id, or clears it
-- to NULL for automatic landing order (#4120).
-- name: SetUserLandingApp :exec
UPDATE users
SET landing_app = sqlc.narg(landing_app)
WHERE id = sqlc.arg(id);

-- SetUserPinnedApps stores an account's ordered pinned drawer app ids as a
-- JSON array (#4662).
-- name: SetUserPinnedApps :exec
UPDATE users
SET pinned_apps = sqlc.arg(pinned_apps)
WHERE id = sqlc.arg(id);

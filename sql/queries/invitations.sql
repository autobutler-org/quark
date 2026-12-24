-- Family member invitations (#4450): single-use, expiring codes created by an
-- admin so a new person can choose their own password and join the Quark. Only
-- the SHA-256 hex digest of the invitation code is stored.

-- LockUserInvitations serializes invitation creation so the pending cap and
-- per-username uniqueness hold across concurrent instances.
-- name: LockUserInvitations :exec
SELECT pg_advisory_xact_lock(
    hashtext(current_schema() || ':user_invitations'),
    0
);

-- DeleteExpiredUserInvitations removes invitations whose expiry has passed.
-- name: DeleteExpiredUserInvitations :exec
DELETE FROM user_invitations
WHERE expires_at <= sqlc.arg(now);

-- CountActiveUserInvitations counts non-expired pending invitations.
-- name: CountActiveUserInvitations :one
SELECT CAST(COUNT(*) AS BIGINT) AS count
FROM user_invitations
WHERE expires_at > sqlc.arg(now);

-- GetActiveUserInvitationByUsername checks whether a non-expired invitation
-- already reserves a username (case-insensitively).
-- name: GetActiveUserInvitationByUsername :one
SELECT id, username, expires_at
FROM user_invitations
WHERE
    LOWER(username) = LOWER(sqlc.arg(username))
    AND expires_at > sqlc.arg(now)
ORDER BY id DESC
LIMIT 1;

-- CreateUserInvitation records a new pending invitation.
-- name: CreateUserInvitation :one
INSERT INTO user_invitations (
    code_hash, username, created_by, apps, landing_app, expires_at, created_at
) VALUES (
    sqlc.arg(code_hash), sqlc.arg(username), sqlc.arg(created_by),
    sqlc.arg(apps), sqlc.arg(landing_app), sqlc.arg(expires_at), sqlc.arg(created_at)
)
RETURNING id, username, created_by, apps, landing_app, expires_at, created_at;

-- ListActiveUserInvitations returns every non-expired pending invitation,
-- newest first.
-- name: ListActiveUserInvitations :many
SELECT id, username, created_by, apps, landing_app, expires_at, created_at
FROM user_invitations
WHERE expires_at > sqlc.arg(now)
ORDER BY created_at DESC, id DESC;

-- GetActiveUserInvitationByCodeHash looks up a non-expired invitation without
-- consuming it, so the onboarding flow can greet the person by username.
-- name: GetActiveUserInvitationByCodeHash :one
SELECT id, username, created_by, apps, landing_app, expires_at, created_at
FROM user_invitations
WHERE
    code_hash = sqlc.arg(code_hash)
    AND expires_at > sqlc.arg(now);

-- ConsumeUserInvitationByCodeHash atomically deletes and returns a live
-- invitation so a code can only be accepted once.
-- name: ConsumeUserInvitationByCodeHash :one
DELETE FROM user_invitations
WHERE
    code_hash = sqlc.arg(code_hash)
    AND expires_at > sqlc.arg(now)
RETURNING id, username, created_by, apps, landing_app, expires_at, created_at;

-- DeleteUserInvitationByID cancels a pending invitation by its id.
-- name: DeleteUserInvitationByID :one
DELETE FROM user_invitations
WHERE id = sqlc.arg(id)
RETURNING id;

-- Resumable upload sessions and group number reservations shared across
-- instances (#2967, S1, S2).

-- LockUploadSessionsAdmit serializes session admission so per-user and overall
-- session caps hold across concurrent instances.
-- name: LockUploadSessionsAdmit :exec
SELECT pg_advisory_xact_lock(
    hashtext(current_schema() || ':upload_sessions'),
    hashtext('admit')
);

-- LockUploadGroups serializes group number reservations within one target
-- directory across concurrent instances.
-- name: LockUploadGroups :exec
SELECT pg_advisory_xact_lock(
    hashtext(current_schema() || ':upload_groups'),
    hashtext(CAST(sqlc.arg(dir_key) AS TEXT))
);

-- ExpireUploadSessions marks every active session past its deadline expired
-- and returns the staged filenames to delete from disk.
-- name: ExpireUploadSessions :many
UPDATE upload_sessions
SET
    state = 'expired',
    updated_at = sqlc.arg(now),
    finished_seq = nextval('upload_sessions_finished_seq')
WHERE
    state IN ('uploading', 'committing')
    AND expires_at < sqlc.arg(now)
RETURNING id, user_id, serial, staged_name;

-- CountActiveUploadSessions counts in-flight sessions overall and for user_id.
-- name: CountActiveUploadSessions :one
SELECT
    CAST(COUNT(*) AS BIGINT) AS total,
    CAST(COUNT(*) FILTER (WHERE user_id = sqlc.arg(user_id)) AS BIGINT) AS owned
FROM upload_sessions
WHERE state IN ('uploading', 'committing');

-- InsertUploadSession records a newly opened resumable upload session.
-- name: InsertUploadSession :exec
INSERT INTO upload_sessions (
    id, user_id, serial, root_dir, file_name, staged_name,
    total_size, committed_offset, overwrite, keep_both, min_number, sha256,
    base_sha256, state, error_text, created_at, updated_at, expires_at, last_progress_at
) VALUES (
    sqlc.arg(id), sqlc.arg(user_id), sqlc.arg(serial), sqlc.arg(root_dir),
    sqlc.arg(file_name), sqlc.arg(staged_name), sqlc.arg(total_size),
    sqlc.arg(committed_offset), sqlc.arg(overwrite), sqlc.arg(keep_both),
    sqlc.arg(min_number), sqlc.arg(sha256), sqlc.arg(base_sha256), 'uploading', '',
    sqlc.arg(created_at), sqlc.arg(updated_at), sqlc.arg(expires_at),
    sqlc.arg(last_progress_at)
);

-- GetActiveUploadSessionForUpdate locks one owner's active session row for a
-- chunk append, describe, cancel, or commit transition.
-- name: GetActiveUploadSessionForUpdate :one
SELECT
    id, user_id, serial, root_dir, file_name, staged_name,
    total_size, committed_offset, overwrite, keep_both, min_number, sha256,
    base_sha256, state, error_text, created_at, updated_at, expires_at, last_progress_at
FROM upload_sessions
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id)
    AND state IN ('uploading', 'committing')
FOR UPDATE;

-- UpdateUploadSessionOffset advances a session's committed byte offset after
-- appending a chunk.
-- name: UpdateUploadSessionOffset :exec
UPDATE upload_sessions
SET
    committed_offset = sqlc.arg(committed_offset),
    updated_at = sqlc.arg(updated_at),
    last_progress_at = sqlc.arg(last_progress_at)
WHERE id = sqlc.arg(id);

-- SetUploadSessionState toggles an active session between uploading and
-- committing.
-- name: SetUploadSessionState :exec
UPDATE upload_sessions
SET
    state = sqlc.arg(state),
    updated_at = sqlc.arg(updated_at)
WHERE id = sqlc.arg(id);

-- FinishUploadSession records a terminal session state and orders it in the
-- user's finished list.
-- name: FinishUploadSession :exec
UPDATE upload_sessions
SET
    state = sqlc.arg(state),
    error_text = sqlc.arg(error_text),
    updated_at = sqlc.arg(updated_at),
    finished_seq = nextval('upload_sessions_finished_seq')
WHERE id = sqlc.arg(id);

-- PruneFinishedUploadSessionsForUser keeps at most limit finished sessions
-- newer than cutoff for one account.
-- name: PruneFinishedUploadSessionsForUser :exec
DELETE FROM upload_sessions AS target
WHERE
    target.user_id = sqlc.arg(user_id)
    AND target.state NOT IN ('uploading', 'committing')
    AND (
        target.updated_at < sqlc.arg(cutoff)
        OR target.id NOT IN (
            SELECT keep.id
            FROM upload_sessions AS keep
            WHERE
                keep.user_id = sqlc.arg(user_id)
                AND keep.state NOT IN ('uploading', 'committing')
            ORDER BY keep.updated_at DESC, keep.finished_seq DESC
            LIMIT sqlc.arg('limit')
        )
    );

-- PruneExpiredFinishedUploadSessions drops finished sessions past their max age.
-- name: PruneExpiredFinishedUploadSessions :exec
DELETE FROM upload_sessions
WHERE
    state NOT IN ('uploading', 'committing')
    AND updated_at < sqlc.arg(cutoff);

-- ListActiveUploadSessionsForUser lists an account's in-flight sessions, oldest
-- first.
-- name: ListActiveUploadSessionsForUser :many
SELECT
    id, user_id, serial, root_dir, file_name, staged_name,
    total_size, committed_offset, state, error_text, created_at, updated_at
FROM upload_sessions
WHERE
    user_id = sqlc.arg(user_id)
    AND state IN ('uploading', 'committing')
ORDER BY created_at ASC, id ASC;

-- ListFinishedUploadSessionsForUser lists an account's recently ended sessions,
-- newest first.
-- name: ListFinishedUploadSessionsForUser :many
SELECT
    id, user_id, serial, root_dir, file_name, staged_name,
    total_size, committed_offset, state, error_text, created_at, updated_at
FROM upload_sessions
WHERE
    user_id = sqlc.arg(user_id)
    AND state NOT IN ('uploading', 'committing')
    AND updated_at >= sqlc.arg(cutoff)
ORDER BY updated_at DESC, finished_seq DESC
LIMIT sqlc.arg('limit');

-- ListActiveStagedNamesForSerial returns the staged basenames currently owned
-- by active sessions on one device, so orphan reaping never deletes a live file.
-- name: ListActiveStagedNamesForSerial :many
SELECT staged_name
FROM upload_sessions
WHERE
    serial = sqlc.arg(serial)
    AND state IN ('uploading', 'committing')
    AND staged_name <> ''
ORDER BY staged_name ASC;

-- GetUploadGroupReservation returns an active group reservation if present.
-- name: GetUploadGroupReservation :one
SELECT user_id, serial, root_dir, group_id, reserved_number, members_json, expires_at
FROM upload_group_reservations
WHERE
    user_id = sqlc.arg(user_id)
    AND serial = sqlc.arg(serial)
    AND root_dir = sqlc.arg(root_dir)
    AND group_id = sqlc.arg(group_id)
    AND expires_at >= sqlc.arg(now);

-- ListActiveUploadGroupReservationsInDir lists non-expired group reservations
-- in one destination directory.
-- name: ListActiveUploadGroupReservationsInDir :many
SELECT user_id, serial, root_dir, group_id, reserved_number, members_json, expires_at
FROM upload_group_reservations
WHERE
    serial = sqlc.arg(serial)
    AND root_dir = sqlc.arg(root_dir)
    AND expires_at >= sqlc.arg(now)
ORDER BY user_id ASC, group_id ASC;

-- UpsertUploadGroupReservation creates or refreshes a group number reservation.
-- name: UpsertUploadGroupReservation :exec
INSERT INTO upload_group_reservations (
    user_id, serial, root_dir, group_id, reserved_number, members_json, expires_at
) VALUES (
    sqlc.arg(user_id), sqlc.arg(serial), sqlc.arg(root_dir), sqlc.arg(group_id),
    sqlc.arg(reserved_number), sqlc.arg(members_json), sqlc.arg(expires_at)
)
ON CONFLICT (user_id, serial, root_dir, group_id) DO UPDATE SET
    reserved_number = EXCLUDED.reserved_number,
    members_json = EXCLUDED.members_json,
    expires_at = EXCLUDED.expires_at;

-- DeleteExpiredUploadGroupReservations removes expired group reservations.
-- name: DeleteExpiredUploadGroupReservations :exec
DELETE FROM upload_group_reservations
WHERE expires_at < sqlc.arg(now);

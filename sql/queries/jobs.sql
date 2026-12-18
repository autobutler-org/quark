-- name: CreateJob :one
INSERT INTO
    jobs (kind, name, params, lane, user_id)
VALUES
    (sqlc.arg(kind), sqlc.arg(name), sqlc.arg(params), sqlc.arg(lane), sqlc.arg(user_id))
RETURNING *;

-- name: GetJob :one
SELECT
    *
FROM
    jobs
WHERE
    id = sqlc.arg(id)
LIMIT
    1;

-- The pending jobs of the given kinds, oldest first, for the dispatcher to
-- pick from by lane. Filtering to kinds this instance registered keeps an
-- older build from claiming and failing a job kind added by a newer release
-- during a rolling upgrade (#2970, J5).
-- Kinds travels as a JSON array in TEXT (db.MarshalStringList) rather than
-- TEXT[] so sqlc's database/sql backend does not import github.com/lib/pq.
-- name: ListPendingJobs :many
SELECT
    id,
    kind,
    lane
FROM
    jobs
WHERE
    status = 'pending'
    AND kind IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB)))
ORDER BY
    id;

-- Serializes claims in one kind's lane until the transaction ends. ClaimJob
-- counts the lane's running jobs, and two instances claiming different rows at
-- once would each count without the other's claim and both start; taking this
-- first gives the claim a snapshot that holds every earlier committed claim.
-- name: LockJobLane :exec
SELECT pg_advisory_xact_lock(hashtext(sqlc.arg(kind)::TEXT), hashtext(sqlc.arg(lane)::TEXT));

-- Claims a pending job for an instance (#2966). Uses PostgreSQL's
-- FOR UPDATE SKIP LOCKED so concurrent instances do not block on or double-claim
-- the same pending row, and enforces the lane's running limit. Run it after
-- LockJobLane in the same transaction, or the limit only holds per instance.
-- name: ClaimJob :one
UPDATE jobs
SET
    status = 'running',
    attempts = attempts + 1,
    started_at = strftime('%Y-%m-%d %H:%M:%f', 'now'),
    owner = sqlc.arg(owner),
    heartbeat_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    jobs.id = (
        SELECT
            candidate.id
        FROM
            jobs AS candidate
        WHERE
            candidate.id = sqlc.arg(id)
            AND candidate.status = 'pending'
            AND (
                SELECT
                    COUNT(*)
                FROM
                    jobs AS busy
                WHERE
                    busy.status = 'running'
                    AND busy.kind = candidate.kind
                    AND busy.lane = candidate.lane
            ) < CAST(sqlc.arg(lane_limit) AS BIGINT)
        FOR UPDATE SKIP LOCKED
    )
RETURNING *;

-- The owner guard keeps an instance whose job was reclaimed from writing to a
-- run that is no longer its own.
-- name: UpdateJobProgress :execrows
UPDATE jobs
SET
    progress = sqlc.arg(progress)
WHERE
    id = sqlc.arg(id)
    AND status = 'running'
    AND owner = sqlc.arg(owner);

-- Only a running job is finished here, so a job canceled while its handler
-- was still unwinding keeps the canceled status Cancel gave it, and only by
-- its owner, so a reclaimed job is settled by the instance that reran it.
-- name: FinishJob :one
UPDATE jobs
SET
    status = sqlc.arg(status),
    error = sqlc.arg(error),
    progress = sqlc.arg(progress),
    finished_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND status = 'running'
    AND owner = sqlc.arg(owner)
RETURNING *;

-- An instance's heartbeat: every job it is still running, which it compares
-- with what it has in memory to learn of one canceled or reclaimed elsewhere.
-- name: HeartbeatJobs :many
UPDATE jobs
SET
    heartbeat_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    owner = sqlc.arg(owner)
    AND status = 'running'
RETURNING id;

-- Puts a job its owner was running back in the queue, for an instance that
-- is shutting down: another one, or this one's next start, runs it again.
-- name: ReleaseJob :one
UPDATE jobs
SET
    status = 'pending',
    progress = 0,
    owner = '',
    heartbeat_at = NULL,
    started_at = NULL
WHERE
    id = sqlc.arg(id)
    AND status = 'running'
    AND owner = sqlc.arg(owner)
RETURNING *;

-- Resets a failed job so it runs again, in the lane its kind picked again.
-- The status guard makes a second, racing retry match no row. created_at is
-- left alone.
-- name: RetryJob :one
UPDATE jobs
SET
    status = 'pending',
    lane = sqlc.arg(lane),
    progress = 0,
    error = '',
    started_at = NULL,
    finished_at = NULL
WHERE
    id = sqlc.arg(id)
    AND status = 'failed'
RETURNING *;

-- name: CancelJob :one
UPDATE jobs
SET
    status = 'canceled',
    finished_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND status IN ('pending', 'running')
RETURNING *;

-- A running job whose owner has not beaten for lease_seconds belongs to an
-- instance that is gone. The database's clock is on both sides of the
-- comparison, so instances need not agree on the time. One that has already
-- started max_attempts times fails here unless its kind is in resumable_kinds
-- (for long-running resumable transfers that must survive more than three
-- restarts or power cuts, #3985); run this before RequeueStaleJobs.
-- name: FailExhaustedStaleJobs :many
UPDATE jobs
SET
    status = 'failed',
    error = sqlc.arg(reason),
    finished_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    status = 'running'
    AND attempts >= sqlc.arg(max_attempts)
    AND kind NOT IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(resumable_kinds) AS TEXT) AS JSONB)))
    AND (
        heartbeat_at IS NULL
        OR heartbeat_at < datetime('now', '-' || CAST(sqlc.arg(lease_seconds) AS BIGINT) || ' seconds')
    )
RETURNING *;

-- Every other running job whose owner stopped beating goes back in the queue
-- for any instance to run.
-- name: RequeueStaleJobs :many
UPDATE jobs
SET
    status = 'pending',
    progress = 0,
    owner = '',
    heartbeat_at = NULL,
    started_at = NULL
WHERE
    status = 'running'
    AND (
        heartbeat_at IS NULL
        OR heartbeat_at < datetime('now', '-' || CAST(sqlc.arg(lease_seconds) AS BIGINT) || ' seconds')
    )
RETURNING *;

-- Drops finished jobs that finished before the cutoff, and every finished job
-- past each owner's newest keep, so job history is bounded per account
-- (#2756). Pending and running jobs are never touched.
-- name: PruneFinishedJobs :execrows
DELETE FROM jobs
WHERE
    jobs.status IN ('completed', 'failed', 'canceled')
    AND (
        jobs.finished_at < sqlc.arg(cutoff)
        OR jobs.id <= (
            SELECT
                newer.id
            FROM
                jobs AS newer
            WHERE
                newer.status IN ('completed', 'failed', 'canceled')
                AND (
                    newer.user_id = jobs.user_id
                    OR (
                        newer.user_id IS NULL
                        AND jobs.user_id IS NULL
                    )
                )
            ORDER BY
                newer.id DESC
            LIMIT
                1
            OFFSET
                CAST(sqlc.arg(keep) AS BIGINT)
        )
    );

-- The backup holding a target device's lock (#3084): idx_jobs_backup_target
-- allows one pending or running snapshot backup per target.
-- name: GetActiveBackupJob :one
SELECT
    *
FROM
    jobs
WHERE
    kind = 'snapshot-backup'
    AND status IN ('pending', 'running')
    AND json_extract(params, '$.targetDeviceSerial') = CAST(sqlc.arg(target_device_serial) AS TEXT)
LIMIT
    1;

-- A pending or running restore reading from a backup drive (#4044): deleting
-- one of the drive's runs waits for it.
-- name: GetActiveRestoreJob :one
SELECT
    *
FROM
    jobs
WHERE
    kind = 'snapshot-restore'
    AND status IN ('pending', 'running')
    AND json_extract(params, '$.backupSerial') = CAST(sqlc.arg(backup_serial) AS TEXT)
LIMIT
    1;

-- The status guard keeps a job finished or canceled since from being touched.
-- name: UpdateJobDetail :exec
UPDATE jobs
SET
    detail = sqlc.arg(detail)
WHERE
    id = sqlc.arg(id)
    AND status = 'running';

-- ListJobs lists every job of the given kinds, newest first.
-- Kinds travels as a JSON array in TEXT (db.MarshalStringList) rather than
-- TEXT[] so sqlc's database/sql backend does not import github.com/lib/pq.
-- name: ListJobs :many
SELECT
    *
FROM
    jobs
WHERE
    kind IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB)))
ORDER BY
    id DESC;

-- ListUserJobs lists one account's jobs of the given kinds, newest first, so a
-- non-admin's listing never loads another account's jobs (#2756).
-- name: ListUserJobs :many
SELECT
    *
FROM
    jobs
WHERE
    user_id = sqlc.arg(user_id)
    AND kind IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB)))
ORDER BY
    id DESC;

-- CountActiveJobsExcludingKind counts pending and running jobs of every kind
-- other than exclude_kind, so automatic updates can defer while backups,
-- conversions, or other background tasks are in flight (#3113).
-- name: CountActiveJobsExcludingKind :one
SELECT
    COUNT(*)
FROM
    jobs
WHERE
    status IN ('pending', 'running')
    AND kind != sqlc.arg(exclude_kind);

-- CountActiveJobsByKind counts pending and running jobs of one kind, so
-- automatic update checks do not queue duplicate runs (#3113).
-- name: CountActiveJobsByKind :one
SELECT
    COUNT(*)
FROM
    jobs
WHERE
    status IN ('pending', 'running')
    AND kind = sqlc.arg(kind);

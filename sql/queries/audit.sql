-- The audit log (#5416): administrative and cross-account actions, appended
-- and never edited. The only update is CoalesceAuditRead, which counts another
-- read into a row written moments ago.

-- name: AppendAuditEvent :one
INSERT INTO audit_events (
    occurred_at,
    actor_user_id,
    actor_username,
    target_user_id,
    target_username,
    action,
    scope,
    reason,
    metadata_json
)
VALUES (
    sqlc.arg(occurred_at),
    sqlc.narg(actor_user_id),
    sqlc.arg(actor_username),
    sqlc.narg(target_user_id),
    sqlc.arg(target_username),
    sqlc.arg(action),
    sqlc.arg(scope),
    sqlc.arg(reason),
    CAST(CAST(sqlc.arg(metadata_json) AS TEXT) AS JSONB)
)
RETURNING id;

-- CoalesceAuditRead adds items to the newest row for the same actor, target,
-- action and folder when that row is no older than since, and moves its
-- lastAt. It returns no row when there is none to add to.
-- name: CoalesceAuditRead :one
UPDATE audit_events
SET
    metadata_json = metadata_json || jsonb_build_object(
        'itemCount',
        COALESCE(CAST(metadata_json ->> 'itemCount' AS BIGINT), 0) + CAST(sqlc.arg(items) AS BIGINT),
        'lastAt',
        CAST(sqlc.arg(last_at) AS TEXT)
    )
WHERE
    id = (
        SELECT
            recent.id
        FROM
            audit_events AS recent
        WHERE
            recent.actor_user_id = sqlc.arg(actor_user_id)
            AND recent.target_user_id = sqlc.arg(target_user_id)
            AND recent.action = sqlc.arg(action)
            AND recent.scope = sqlc.arg(scope)
            AND recent.occurred_at >= sqlc.arg(since)
        ORDER BY
            recent.id DESC
        LIMIT 1
    )
RETURNING id;

-- ListAuditEventsForTarget pages one account's events, newest first. A
-- before_id of zero starts at the newest.
-- name: ListAuditEventsForTarget :many
SELECT
    id,
    occurred_at,
    actor_user_id,
    actor_username,
    target_user_id,
    target_username,
    action,
    scope,
    reason,
    CAST(metadata_json AS TEXT) AS metadata_json
FROM
    audit_events
WHERE
    target_user_id = sqlc.arg(target_user_id)
    AND (
        CAST(sqlc.arg(before_id) AS BIGINT) = 0
        OR id < CAST(sqlc.arg(before_id) AS BIGINT)
    )
ORDER BY
    id DESC
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- ListAuditEvents pages every event, newest first. A before_id of zero starts
-- at the newest.
-- name: ListAuditEvents :many
SELECT
    id,
    occurred_at,
    actor_user_id,
    actor_username,
    target_user_id,
    target_username,
    action,
    scope,
    reason,
    CAST(metadata_json AS TEXT) AS metadata_json
FROM
    audit_events
WHERE
    CAST(sqlc.arg(before_id) AS BIGINT) = 0
    OR id < CAST(sqlc.arg(before_id) AS BIGINT)
ORDER BY
    id DESC
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- TrimAuditEvents deletes rows older than the cutoff, always keeping the
-- newest keep rows whatever their age.
-- name: TrimAuditEvents :execrows
DELETE FROM audit_events
WHERE
    audit_events.occurred_at < sqlc.arg(cutoff)
    AND audit_events.id <= (
        SELECT
            kept.id
        FROM
            audit_events AS kept
        ORDER BY
            kept.id DESC
        LIMIT 1 OFFSET CAST(sqlc.arg(keep) AS BIGINT)
    );

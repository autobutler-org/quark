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
-- at the newest. A non-empty account keeps the events that account did or
-- that were done to it, by the username recorded at the time. actions is a
-- JSON list of actions to keep; an empty list keeps them all.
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
    (
        CAST(sqlc.arg(before_id) AS BIGINT) = 0
        OR id < CAST(sqlc.arg(before_id) AS BIGINT)
    )
    AND (
        CAST(sqlc.arg(account) AS TEXT) = ''
        OR actor_username = CAST(sqlc.arg(account) AS TEXT)
        OR target_username = CAST(sqlc.arg(account) AS TEXT)
    )
    AND (
        jsonb_array_length(CAST(CAST(sqlc.arg(actions) AS TEXT) AS JSONB)) = 0
        OR action IN (
            SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(actions) AS TEXT) AS JSONB))
        )
    )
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

-- MarkAccountActivitySeen records the newest event an account has looked at
-- in its Account activity. It never moves back, and never past the newest
-- event there is.
-- name: MarkAccountActivitySeen :exec
INSERT INTO audit_event_reads (user_id, account_seen_id)
VALUES (
    sqlc.arg(user_id),
    LEAST(
        CAST(sqlc.arg(event_id) AS BIGINT),
        (SELECT COALESCE(MAX(newest.id), 0) FROM audit_events AS newest)
    )
)
ON CONFLICT (user_id) DO UPDATE
SET
    account_seen_id = GREATEST(audit_event_reads.account_seen_id, excluded.account_seen_id);

-- MarkHouseholdActivitySeen records the newest event an admin has looked at
-- in the Activity log. It never moves back, and never past the newest event
-- there is.
-- name: MarkHouseholdActivitySeen :exec
INSERT INTO audit_event_reads (user_id, household_seen_id)
VALUES (
    sqlc.arg(user_id),
    LEAST(
        CAST(sqlc.arg(event_id) AS BIGINT),
        (SELECT COALESCE(MAX(newest.id), 0) FROM audit_events AS newest)
    )
)
ON CONFLICT (user_id) DO UPDATE
SET
    household_seen_id = GREATEST(audit_event_reads.household_seen_id, excluded.household_seen_id);

-- NewestUnseenAccountActivity is the newest event done to an account since
-- it last looked at its Account activity, with how many there are. Only the
-- listed actions count (a JSON list), no older than since. One the account
-- did itself counts only when its action is in own_actions (a JSON list).
-- name: NewestUnseenAccountActivity :one
SELECT
    e.action,
    e.actor_username,
    COUNT(*) OVER () AS unseen
FROM
    audit_events AS e
WHERE
    e.target_user_id = CAST(sqlc.arg(user_id) AS BIGINT)
    AND e.id > COALESCE(
        (
            SELECT r.account_seen_id
            FROM audit_event_reads AS r
            WHERE r.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        ),
        0
    )
    AND e.occurred_at >= sqlc.arg(since)
    AND e.action IN (
        SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(actions) AS TEXT) AS JSONB))
    )
    AND (
        e.actor_user_id IS DISTINCT FROM CAST(sqlc.arg(user_id) AS BIGINT)
        OR e.action IN (
            SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(own_actions) AS TEXT) AS JSONB))
        )
    )
ORDER BY
    e.id DESC
LIMIT 1;

-- NewestUnseenHouseholdActivity is the newest event between other accounts
-- since an admin last looked at the Activity log, with how many there are.
-- Only the listed actions count (a JSON list), no older than since.
-- name: NewestUnseenHouseholdActivity :one
SELECT
    e.action,
    e.actor_username,
    e.target_username,
    COUNT(*) OVER () AS unseen
FROM
    audit_events AS e
WHERE
    e.id > COALESCE(
        (
            SELECT r.household_seen_id
            FROM audit_event_reads AS r
            WHERE r.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        ),
        0
    )
    AND e.occurred_at >= sqlc.arg(since)
    AND e.action IN (
        SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(actions) AS TEXT) AS JSONB))
    )
    AND e.actor_user_id IS DISTINCT FROM CAST(sqlc.arg(user_id) AS BIGINT)
    AND e.target_user_id IS DISTINCT FROM CAST(sqlc.arg(user_id) AS BIGINT)
ORDER BY
    e.id DESC
LIMIT 1;

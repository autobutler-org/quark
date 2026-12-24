-- name: GetDefaultCalendar :one
SELECT
    *
FROM
    calendars
WHERE
    is_default = 1
LIMIT
    1;

-- name: CreateCalendarEvent :one
INSERT INTO
    calendar_events (
        calendar_id,
        title,
        notes,
        location,
        starts_at,
        ends_at,
        all_day,
        time_zone,
        repeat,
        repeat_interval,
        repeat_weekdays,
        repeat_monthly_by,
        reminder_minutes,
        color_index,
        repeat_until,
        created_by,
        excluded_starts,
        external_uid,
        for_household,
        kind,
        private
    )
VALUES
    (
        sqlc.arg(calendar_id),
        sqlc.arg(title),
        sqlc.arg(notes),
        sqlc.arg(location),
        sqlc.arg(starts_at),
        sqlc.arg(ends_at),
        sqlc.arg(all_day),
        sqlc.arg(time_zone),
        sqlc.arg(repeat),
        sqlc.arg(repeat_interval),
        sqlc.arg(repeat_weekdays),
        sqlc.arg(repeat_monthly_by),
        sqlc.arg(reminder_minutes),
        sqlc.arg(color_index),
        sqlc.arg(repeat_until),
        sqlc.arg(created_by),
        sqlc.arg(excluded_starts),
        sqlc.arg(external_uid),
        sqlc.arg(for_household),
        sqlc.arg(kind),
        sqlc.arg(private)
    )
RETURNING *;

-- Reads carry the owner's username, empty for an event with no owner (#2544),
-- the accounts the event is for as a JSON array of {id, username} (#4833),
-- and whether the event belongs to a followed calendar, which makes it
-- read-only (#4882).
-- name: GetCalendarEvent :one
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people,
    CAST(calendars.url <> '' AS BOOLEAN) AS followed
FROM
    calendar_events
    JOIN calendars ON calendars.id = calendar_events.calendar_id
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.id = sqlc.arg(id)
    AND calendar_events.deleted_at IS NULL
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
LIMIT
    1;

-- Every event of a calendar visible to viewer_id, for the iCalendar export
-- and import (#1151, #4840).
-- name: ListCalendarEvents :many
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people
FROM
    calendar_events
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.calendar_id = sqlc.arg(calendar_id)
    AND calendar_events.deleted_at IS NULL
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
ORDER BY
    calendar_events.starts_at,
    calendar_events.id;

-- External UIDs held by private events not visible to viewer_id, so an
-- iCalendar import by another account avoids colliding with
-- idx_calendar_events_external_uid without reading those events (#4840).
-- name: ListHiddenCalendarExternalUIDs :many
SELECT
    external_uid
FROM
    calendar_events
WHERE
    calendar_id = sqlc.arg(calendar_id)
    AND deleted_at IS NULL
    AND external_uid <> ''
    AND private
    AND (
        created_by IS NULL
        OR created_by != CAST(sqlc.arg(viewer_id) AS BIGINT)
    )
ORDER BY
    external_uid;

-- A one-off event is listed when it overlaps [range_start, range_end). A
-- repeating event is listed when its series starts before range_end and has
-- not ended before ended_before (#2535), since any of its occurrences may fall
-- in the range; the app expands them. A series with no end never ends. Every
-- calendar is listed: the household's own and each followed one (#4882).
-- name: ListCalendarEventsInRange :many
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people,
    CAST(calendars.url <> '' AS BOOLEAN) AS followed
FROM
    calendar_events
    JOIN calendars ON calendars.id = calendar_events.calendar_id
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.deleted_at IS NULL
    AND calendar_events.starts_at < sqlc.arg(range_end)
    AND (
        calendar_events.repeat != 'none'
        OR calendar_events.ends_at > sqlc.arg(range_start)
    )
    AND (
        calendar_events.repeat_until IS NULL
        OR calendar_events.repeat_until >= CAST(sqlc.arg(ended_before) AS TEXT)
    )
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
ORDER BY
    calendar_events.starts_at,
    calendar_events.id;

-- Finds events across the household calendar and every followed calendar whose
-- title, location or notes contain pattern, ignoring case (#4825). pattern is
-- a lowercased LIKE pattern with '\' escaping. Active repeating series and
-- newer events sort ahead of older one-offs so the limit keeps what matters.
-- name: SearchCalendarEvents :many
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people,
    CAST(calendars.url <> '' AS BOOLEAN) AS followed
FROM
    calendar_events
    JOIN calendars ON calendars.id = calendar_events.calendar_id
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.deleted_at IS NULL
    AND (
        LOWER(calendar_events.title) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(calendar_events.location) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
        OR LOWER(calendar_events.notes) LIKE CAST(sqlc.arg(pattern) AS TEXT) ESCAPE '\'
    )
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
ORDER BY
    CASE
        WHEN calendar_events.repeat != 'none'
        AND (
            calendar_events.repeat_until IS NULL
            OR calendar_events.repeat_until >= CAST(sqlc.arg(today) AS TEXT)
        ) THEN 0
        ELSE 1
    END,
    calendar_events.starts_at DESC,
    calendar_events.id DESC
LIMIT
    CAST(sqlc.arg('limit') AS BIGINT);

-- name: UpdateCalendarEvent :one
UPDATE calendar_events
SET
    title = sqlc.arg(title),
    notes = sqlc.arg(notes),
    location = sqlc.arg(location),
    starts_at = sqlc.arg(starts_at),
    ends_at = sqlc.arg(ends_at),
    all_day = sqlc.arg(all_day),
    time_zone = sqlc.arg(time_zone),
    repeat = sqlc.arg(repeat),
    repeat_interval = sqlc.arg(repeat_interval),
    repeat_weekdays = sqlc.arg(repeat_weekdays),
    repeat_monthly_by = sqlc.arg(repeat_monthly_by),
    reminder_minutes = sqlc.arg(reminder_minutes),
    color_index = sqlc.arg(color_index),
    repeat_until = sqlc.arg(repeat_until),
    excluded_starts = sqlc.arg(excluded_starts),
    for_household = sqlc.arg(for_household),
    kind = sqlc.arg(kind),
    private = sqlc.arg(private),
    sync_version = nextval('calendar_events_sync_version_seq'),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND deleted_at IS NULL
    AND (
        NOT private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
    AND (
        NOT CAST(sqlc.arg(check_sync_version) AS BOOLEAN)
        OR sync_version = CAST(sqlc.arg(expected_sync_version) AS BIGINT)
    )
RETURNING *;

-- A second import of an event writes the file's copy over what the file
-- carries, and names the event by its id (#4878). The reminder and color are
-- Quark's own and stay as they were.
-- name: UpdateCalendarEventFromICal :exec
UPDATE calendar_events
SET
    title = sqlc.arg(title),
    notes = sqlc.arg(notes),
    location = sqlc.arg(location),
    starts_at = sqlc.arg(starts_at),
    ends_at = sqlc.arg(ends_at),
    all_day = sqlc.arg(all_day),
    time_zone = sqlc.arg(time_zone),
    repeat = sqlc.arg(repeat),
    repeat_interval = sqlc.arg(repeat_interval),
    repeat_weekdays = sqlc.arg(repeat_weekdays),
    repeat_monthly_by = sqlc.arg(repeat_monthly_by),
    repeat_until = sqlc.arg(repeat_until),
    excluded_starts = sqlc.arg(excluded_starts),
    external_uid = sqlc.arg(external_uid),
    sync_version = nextval('calendar_events_sync_version_seq'),
    updated_at = strftime('%Y-%m-%d %H:%M:%f', 'now')
WHERE
    id = sqlc.arg(id)
    AND deleted_at IS NULL
    AND (
        NOT private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    );

-- Hard-deletes a calendar event (followed calendar refreshes and iCalendar
-- cancellations). User deletes go through SoftDeleteCalendarEvent (#4828).
-- name: DeleteCalendarEvent :execrows
DELETE FROM calendar_events
WHERE
    id = sqlc.arg(id)
    AND (
        NOT private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    );

-- Marks a household calendar event deleted so it can be undone or restored for
-- 30 days (#4828).
-- name: SoftDeleteCalendarEvent :execrows
UPDATE calendar_events
SET
    deleted_at = CURRENT_TIMESTAMP,
    deleted_by = sqlc.arg(deleted_by),
    sync_version = nextval('calendar_events_sync_version_seq')
WHERE
    id = sqlc.arg(id)
    AND deleted_at IS NULL
    AND (
        NOT private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    );

-- Brings a soft-deleted event back as it was (#4828). If a re-import has since
-- taken its external_uid on the same calendar, the restored event drops the
-- UID so both can live side by side.
-- name: RestoreCalendarEvent :execrows
UPDATE calendar_events AS target
SET
    deleted_at = NULL,
    deleted_by = NULL,
    sync_version = nextval('calendar_events_sync_version_seq'),
    external_uid = CASE
        WHEN target.external_uid <> ''
        AND EXISTS (
            SELECT
                1
            FROM
                calendar_events AS live
            WHERE
                live.calendar_id = target.calendar_id
                AND live.external_uid = target.external_uid
                AND live.deleted_at IS NULL
                AND live.id <> target.id
        ) THEN ''
        ELSE target.external_uid
    END
WHERE
    target.id = sqlc.arg(id)
    AND target.deleted_at IS NOT NULL
    AND (
        NOT target.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND target.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    );

-- Soft-deleted events, newest deleted first, with who deleted each (#4828).
-- name: ListDeletedCalendarEvents :many
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(owner_user.username, '') AS TEXT) AS owner_name,
    CAST(COALESCE(deleted_by_user.username, '') AS TEXT) AS deleted_by_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people,
    CAST(calendars.url <> '' AS BOOLEAN) AS followed
FROM
    calendar_events
    JOIN calendars ON calendars.id = calendar_events.calendar_id
    LEFT JOIN users AS owner_user ON owner_user.id = calendar_events.created_by
    LEFT JOIN users AS deleted_by_user ON deleted_by_user.id = calendar_events.deleted_by
WHERE
    calendar_events.deleted_at IS NOT NULL
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
ORDER BY
    calendar_events.deleted_at DESC,
    calendar_events.id DESC;

-- Permanently removes events deleted before cutoff (30 days ago) (#4828).
-- name: PurgeDeletedCalendarEvents :execrows
DELETE FROM calendar_events
WHERE
    deleted_at IS NOT NULL
    AND deleted_at < CAST(sqlc.arg(cutoff) AS TIMESTAMPTZ);

-- Looks up a live household event by its namespaced external_uid for
-- idempotent client creates (#4890).
-- name: GetCalendarEventByExternalUID :one
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people,
    CAST(calendars.url <> '' AS BOOLEAN) AS followed
FROM
    calendar_events
    JOIN calendars ON calendars.id = calendar_events.calendar_id
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.calendar_id = sqlc.arg(calendar_id)
    AND calendar_events.external_uid = sqlc.arg(external_uid)
    AND calendar_events.deleted_at IS NULL
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
LIMIT
    1;

-- Household calendar events visible to viewer_id whose sync_version moved past
-- since_version, including soft-deleted rows when include_deleted is true
-- (#4890). Never reads followed calendars (caller passes default calendar id).
-- name: ListCalendarEventsSinceSyncVersion :many
SELECT
    sqlc.embed(calendar_events),
    CAST(COALESCE(users.username, '') AS TEXT) AS owner_name,
    CAST(
        COALESCE(
            (
                SELECT
                    jsonb_agg(
                        jsonb_build_object('id', people.id, 'username', people.username)
                        ORDER BY
                            people.username
                    )
                FROM
                    calendar_event_people AS event_people
                    JOIN users AS people ON people.id = event_people.user_id
                WHERE
                    event_people.event_id = calendar_events.id
            ),
            '[]'::JSONB
        ) AS TEXT
    ) AS people
FROM
    calendar_events
    LEFT JOIN users ON users.id = calendar_events.created_by
WHERE
    calendar_events.calendar_id = sqlc.arg(calendar_id)
    AND calendar_events.sync_version > sqlc.arg(since_version)
    AND (
        CAST(sqlc.arg(include_deleted) AS BOOLEAN)
        OR calendar_events.deleted_at IS NULL
    )
    AND (
        NOT calendar_events.private
        OR (
            CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
            AND calendar_events.created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
        )
    )
ORDER BY
    calendar_events.sync_version,
    calendar_events.id;

-- Highest sync_version visible to viewer_id across the default calendar (live
-- and soft-deleted) and visible tombstones, so an initial sync or empty delta
-- tracks the right watermark without revealing another account's private
-- activity (#4890).
-- name: GetCalendarSyncWatermark :one
SELECT
    CAST(
        GREATEST(
            COALESCE(
                (
                    SELECT
                        MAX(sync_version)
                    FROM
                        calendar_events
                    WHERE
                        calendar_id = sqlc.arg(calendar_id)
                        AND (
                            NOT private
                            OR (
                                CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
                                AND created_by = CAST(sqlc.arg(viewer_id) AS BIGINT)
                            )
                        )
                ),
                0
            ),
            COALESCE(
                (
                    SELECT
                        MAX(sync_version)
                    FROM
                        calendar_sync_tombstones
                    WHERE
                        (
                            hidden_from_non_owner
                            AND (
                                owner_id IS NULL
                                OR owner_id != CAST(sqlc.arg(viewer_id) AS BIGINT)
                            )
                        )
                        OR (
                            NOT hidden_from_non_owner
                            AND (
                                owner_id IS NULL
                                OR (
                                    CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
                                    AND owner_id = CAST(sqlc.arg(viewer_id) AS BIGINT)
                                )
                            )
                        )
                ),
                0
            )
        ) AS BIGINT
    ) AS max_visible_version;

-- Records a sync tombstone for a hard-deleted household event or an event that
-- flipped from public to private (#4890). Passing sync_version = 0 allocates
-- the next value from calendar_events_sync_version_seq.
-- name: RecordCalendarSyncTombstone :exec
INSERT INTO
    calendar_sync_tombstones (
        event_id,
        sync_version,
        hidden_from_non_owner,
        owner_id
    )
VALUES
    (
        sqlc.arg(event_id),
        COALESCE(
            NULLIF(CAST(sqlc.arg(sync_version) AS BIGINT), 0),
            nextval('calendar_events_sync_version_seq')
        ),
        sqlc.arg(hidden_from_non_owner),
        sqlc.arg(owner_id)
    );

-- Sync tombstones visible to viewer_id after since_version (#4890).
-- name: ListCalendarSyncTombstonesSince :many
SELECT
    event_id,
    sync_version
FROM
    calendar_sync_tombstones
WHERE
    sync_version > sqlc.arg(since_version)
    AND (
        (
            hidden_from_non_owner
            AND (
                owner_id IS NULL
                OR owner_id != CAST(sqlc.arg(viewer_id) AS BIGINT)
            )
        )
        OR (
            NOT hidden_from_non_owner
            AND (
                owner_id IS NULL
                OR (
                    CAST(sqlc.arg(viewer_id) AS BIGINT) > 0
                    AND owner_id = CAST(sqlc.arg(viewer_id) AS BIGINT)
                )
            )
        )
    )
ORDER BY
    sync_version,
    event_id;

-- Permanently removes calendar sync tombstones older than cutoff (30 days)
-- alongside PurgeDeletedCalendarEvents (#4890).
-- name: PurgeCalendarSyncTombstones :execrows
DELETE FROM calendar_sync_tombstones
WHERE
    recorded_at < CAST(sqlc.arg(cutoff) AS TIMESTAMPTZ);

-- Followed calendars (#4882). A followed calendar is a calendars row with a
-- url; the household's own calendar has none.
-- name: CountFollowedCalendarsByUser :one
SELECT
    COUNT(*)
FROM
    calendars
WHERE
    url <> ''
    AND added_by = sqlc.arg(added_by);

-- name: CreateFollowedCalendar :one
INSERT INTO
    calendars (name, url, added_by, color_index)
VALUES
    (
        sqlc.arg(name),
        sqlc.arg(url),
        sqlc.arg(added_by),
        sqlc.arg(color_index)
    )
RETURNING *;

-- name: GetFollowedCalendar :one
SELECT
    sqlc.embed(calendars),
    CAST(COALESCE(users.username, '') AS TEXT) AS added_by_name
FROM
    calendars
    LEFT JOIN users ON users.id = calendars.added_by
WHERE
    calendars.id = sqlc.arg(id)
    AND calendars.url <> ''
LIMIT
    1;

-- name: ListFollowedCalendars :many
SELECT
    sqlc.embed(calendars),
    CAST(COALESCE(users.username, '') AS TEXT) AS added_by_name
FROM
    calendars
    LEFT JOIN users ON users.id = calendars.added_by
WHERE
    calendars.url <> ''
ORDER BY
    calendars.name,
    calendars.id;

-- name: ListDueFollowedCalendars :many
SELECT
    *
FROM
    calendars
WHERE
    url <> ''
    AND (
        next_fetch_at IS NULL
        OR next_fetch_at <= sqlc.arg(now)
    )
ORDER BY
    next_fetch_at NULLS FIRST,
    id;

-- name: UpdateFollowedCalendar :one
UPDATE calendars
SET
    name = sqlc.arg(name),
    color_index = sqlc.arg(color_index)
WHERE
    id = sqlc.arg(id)
    AND url <> ''
RETURNING *;

-- A followed calendar's events take its color, so a recolor repaints them.
-- name: SetCalendarEventsColor :exec
UPDATE calendar_events
SET
    color_index = sqlc.arg(color_index)
WHERE
    calendar_id = sqlc.arg(calendar_id);

-- Its events go with it (ON DELETE CASCADE).
-- name: DeleteFollowedCalendar :execrows
DELETE FROM calendars
WHERE
    id = sqlc.arg(id)
    AND url <> '';

-- name: RecordFollowedCalendarSuccess :exec
UPDATE calendars
SET
    etag = sqlc.arg(etag),
    last_modified = sqlc.arg(last_modified),
    last_fetched_at = sqlc.arg(last_fetched_at),
    next_fetch_at = sqlc.arg(next_fetch_at),
    last_error = '',
    consecutive_failures = 0
WHERE
    id = sqlc.arg(id);

-- name: RecordFollowedCalendarFailure :exec
UPDATE calendars
SET
    last_error = sqlc.arg(last_error),
    consecutive_failures = sqlc.arg(consecutive_failures),
    next_fetch_at = sqlc.arg(next_fetch_at)
WHERE
    id = sqlc.arg(id);

-- The accounts a calendar event may name (#4833), found by username. A
-- pending account is not one yet.
-- name: ResolveCalendarPeople :many
SELECT
    id,
    username
FROM
    users
WHERE
    status != 'pending'
    AND username IN (
        SELECT
            jsonb_array_elements_text(CAST(CAST(sqlc.arg(usernames) AS TEXT) AS JSONB))
    )
ORDER BY
    username;

-- name: ClearCalendarEventPeople :exec
DELETE FROM calendar_event_people
WHERE
    event_id = sqlc.arg(event_id);

-- user_ids is a JSON array of account ids.
-- name: AddCalendarEventPeople :exec
INSERT INTO
    calendar_event_people (event_id, user_id)
SELECT
    sqlc.arg(event_id),
    CAST(ids.value AS BIGINT)
FROM
    jsonb_array_elements_text(CAST(CAST(sqlc.arg(user_ids) AS TEXT) AS JSONB)) AS ids (value)
ON CONFLICT DO NOTHING;

-- Every account an event can name, with the calendar color it chose in its
-- settings (#4838), or -1 when it never chose one, in the order the accounts
-- were made: an account that never chose takes its color from its place in
-- that order. A pending account is not one yet.
-- name: ListCalendarPersonColors :many
SELECT
    u.id,
    u.username,
    u.status,
    CAST(
        COALESCE(
            CAST(CAST(s.settings AS JSONB) ->> 'calendarColor' AS BIGINT),
            -1
        ) AS BIGINT
    ) AS calendar_color
FROM
    users AS u
    LEFT JOIN user_settings AS s ON s.user_id = u.id
WHERE
    u.status != 'pending'
ORDER BY
    u.id;

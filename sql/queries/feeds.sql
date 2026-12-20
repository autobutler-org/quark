-- Feed subscriptions (#3714) and feeds published to groups (#5175). Every
-- query takes the account's user_id, so no call can reach another account's
-- personal rows. A feed is published while it has a feed_groups row; then it
-- belongs to nobody's subscriptions. Which feeds an account sees is the
-- feed_viewers view (migration 105), and every per-account query below joins
-- it rather than spelling the rule out again. url is a credential and is
-- returned only to the account that subscribed, or to an admin for a
-- published feed.

-- ListFeeds returns an account's personal subscriptions, filed folders first.
-- Published feeds are not in it, the publisher's included.
-- name: ListFeeds :many
SELECT
    *
FROM
    feeds
WHERE
    user_id = sqlc.arg(user_id)
    AND NOT EXISTS (
        SELECT
            1
        FROM
            feed_groups AS fg
        WHERE
            fg.feed_id = feeds.id
    )
ORDER BY
    LOWER(folder),
    LOWER(CASE WHEN name = '' THEN title ELSE name END),
    id;

-- ListFeedsForUser returns what an account sees in its feed list: its personal
-- subscriptions and the published feeds it sees, the ones it hid included and
-- marked hidden, filed folders first.
-- name: ListFeedsForUser :many
SELECT
    sqlc.embed(f),
    v.published,
    v.hidden
FROM
    feeds AS f
    JOIN feed_viewers AS v ON v.feed_id = f.id
    AND v.user_id = sqlc.arg(user_id)
ORDER BY
    LOWER(f.folder),
    LOWER(CASE WHEN f.name = '' THEN f.title ELSE f.name END),
    f.id;

-- ListPublishedFeeds returns every published feed, oldest first.
-- name: ListPublishedFeeds :many
SELECT
    *
FROM
    feeds
WHERE
    EXISTS (
        SELECT
            1
        FROM
            feed_groups AS fg
        WHERE
            fg.feed_id = feeds.id
    )
ORDER BY
    id;

-- HasPublishedFeed reports whether any feed is published: promoting or
-- demoting an account changes its feed list only then.
-- name: HasPublishedFeed :one
SELECT
    CAST(EXISTS (
        SELECT
            1
        FROM
            feed_groups
    ) AS BOOLEAN) AS published;

-- GetFeed returns one feed an account sees, hidden or not, with whether it is
-- published and whether the account hid it. Another account's personal id,
-- or a published feed the account does not see, finds nothing.
-- name: GetFeed :one
SELECT
    sqlc.embed(f),
    v.published,
    v.hidden
FROM
    feeds AS f
    JOIN feed_viewers AS v ON v.feed_id = f.id
    AND v.user_id = sqlc.arg(user_id)
WHERE
    f.id = sqlc.arg(id);

-- LockFeedPublish serializes publishing url until the transaction ends, so
-- two admins publishing one address at once cannot both pass
-- PublishedFeedHasURL. Every publish runs it first.
-- name: LockFeedPublish :exec
SELECT pg_advisory_xact_lock(hashtext(current_schema() || ':feed-publish:' || CAST(sqlc.arg(url) AS TEXT)));

-- PublishedFeedHasURL reports whether a published feed other than id already
-- has url, so an address is published once.
-- name: PublishedFeedHasURL :one
SELECT
    CAST(EXISTS (
        SELECT
            1
        FROM
            feeds AS f
        WHERE
            f.url = sqlc.arg(url)
            AND f.id <> sqlc.arg(id)
            AND EXISTS (
                SELECT
                    1
                FROM
                    feed_groups AS fg
                WHERE
                    fg.feed_id = f.id
            )
    ) AS BOOLEAN) AS taken;

-- CreateFeed stores a feed for user_id: their subscription, or, once
-- AddFeedGroups gives it groups, a feed they publish. A second row with the
-- same url for the same account is a unique violation. url is stored whole,
-- token included.
-- name: CreateFeed :one
INSERT INTO feeds (
    user_id,
    url,
    title,
    name,
    site_link,
    icon,
    folder
) VALUES (
    sqlc.arg(user_id), sqlc.arg(url), sqlc.arg(title), sqlc.arg(name), sqlc.arg(site_link), sqlc.arg(icon), sqlc.arg(folder)
)
RETURNING
    *;

-- CreateFeedScheduled stores an imported personal subscription with an
-- explicit initial next_fetch_at schedule while leaving last_fetched_at NULL
-- so its first poll is treated as FirstSync (#3718). A duplicate
-- (user_id, url) is a unique violation.
-- name: CreateFeedScheduled :one
INSERT INTO feeds (
    user_id,
    url,
    title,
    name,
    site_link,
    icon,
    folder,
    next_fetch_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(url),
    sqlc.arg(title),
    sqlc.arg(name),
    sqlc.arg(site_link),
    sqlc.arg(icon),
    sqlc.arg(folder),
    CAST(sqlc.narg(next_fetch_at) AS TIMESTAMPTZ)
)
RETURNING
    *;

-- UpdateFeed renames a feed the account sees, moves it to another folder, or
-- updates its notification mode. A feed the account does not see updates
-- nothing and returns no row. Who may change a published feed is the
-- caller's check. The feed URL is not changed here.
-- name: UpdateFeed :one
UPDATE feeds
SET
    name = sqlc.arg(name),
    folder = sqlc.arg(folder),
    notify_mode = sqlc.arg(notify_mode),
    updated_at = CURRENT_TIMESTAMP
WHERE
    id = sqlc.arg(id)
    AND id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
    )
RETURNING
    *;

-- DeleteFeed removes a feed the account sees and, by the foreign keys, its
-- entries, groups and hides. A feed the account does not see deletes
-- nothing. Who may remove a published feed is the caller's check.
-- name: DeleteFeed :execrows
DELETE FROM feeds
WHERE
    id = sqlc.arg(id)
    AND id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
    );

-- ClearFeedGroups unpublishes a feed: with no groups it is its user_id's
-- personal feed again.
-- name: ClearFeedGroups :exec
DELETE FROM feed_groups
WHERE
    feed_id = sqlc.arg(feed_id);

-- AddFeedGroups publishes a feed to the groups in group_ids, a JSON array of
-- ids. An id naming no group adds nothing, so the caller compares the count
-- with the ids it asked for. A group the feed already has adds nothing too.
-- name: AddFeedGroups :execrows
INSERT INTO feed_groups (
    feed_id,
    group_id
)
SELECT
    CAST(sqlc.arg(feed_id) AS BIGINT),
    g.id
FROM
    groups AS g
WHERE
    g.id IN (
        SELECT
            CAST(jsonb_array_elements_text(CAST(CAST(sqlc.arg(group_ids) AS TEXT) AS JSONB)) AS BIGINT)
    )
ON CONFLICT (feed_id, group_id) DO NOTHING;

-- ListFeedGroups returns the groups each published feed reaches, or one
-- feed's when feed_id is set, the built-in everyone group first. Only admins
-- are shown them.
-- name: ListFeedGroups :many
SELECT
    fg.feed_id,
    g.id,
    g.name
FROM
    feed_groups AS fg
    JOIN groups AS g ON g.id = fg.group_id
WHERE
    CAST(sqlc.narg(feed_id) AS BIGINT) IS NULL
    OR fg.feed_id = CAST(sqlc.narg(feed_id) AS BIGINT)
ORDER BY
    fg.feed_id,
    g.builtin DESC,
    LOWER(g.name),
    g.id;

-- ListFeedAudience returns every account that sees a feed, the ones that hid
-- it included, with whether it is published: who a change to it or a sync of
-- it is sent to.
-- name: ListFeedAudience :many
SELECT
    v.user_id,
    v.published
FROM
    feed_viewers AS v
WHERE
    v.feed_id = sqlc.arg(feed_id)
ORDER BY
    v.user_id;

-- ListGroupFeedAudience returns every account that sees a feed published to
-- a group, for an admin about to delete the group to tell them to reload.
-- name: ListGroupFeedAudience :many
SELECT DISTINCT
    v.user_id
FROM
    feed_viewers AS v
    JOIN feed_groups AS fg ON fg.feed_id = v.feed_id
WHERE
    fg.group_id = sqlc.arg(group_id)
ORDER BY
    v.user_id;

-- HideFeed hides a published feed for one account. Hiding it twice is not an
-- error.
-- name: HideFeed :exec
INSERT INTO feed_hides (
    user_id,
    feed_id
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(feed_id)
)
ON CONFLICT (user_id, feed_id) DO NOTHING;

-- ShowFeed shows a hidden published feed to one account again.
-- name: ShowFeed :exec
DELETE FROM feed_hides
WHERE
    user_id = sqlc.arg(user_id)
    AND feed_id = sqlc.arg(feed_id);

-- ReassignPublishedFeeds hands every published feed one account published to
-- an heir, before that account is deleted, so the feed outlives it. An heir
-- who subscribes to the same address is a unique violation.
-- name: ReassignPublishedFeeds :execrows
UPDATE feeds
SET
    user_id = sqlc.arg(to_user_id),
    updated_at = CURRENT_TIMESTAMP
WHERE
    user_id = sqlc.arg(from_user_id)
    AND EXISTS (
        SELECT
            1
        FROM
            feed_groups AS fg
        WHERE
            fg.feed_id = feeds.id
    );

-- ListDueFeeds returns subscriptions that have never been scheduled or whose
-- next_fetch_at is at or before now, oldest due first.
-- name: ListDueFeeds :many
SELECT
    *
FROM
    feeds
WHERE
    next_fetch_at IS NULL
    OR next_fetch_at <= CAST(sqlc.arg(now) AS TIMESTAMPTZ)
ORDER BY
    next_fetch_at ASC NULLS FIRST,
    id ASC;

-- RecordFeedSyncSuccess updates conditional-GET validators, timestamps,
-- dedupe_anomaly flag, and backfills empty publisher metadata after a 200 or
-- 304 sync response.
-- name: RecordFeedSyncSuccess :one
UPDATE feeds
SET
    title = CASE WHEN title = '' THEN sqlc.arg(title) ELSE title END,
    site_link = CASE WHEN site_link = '' THEN sqlc.arg(site_link) ELSE site_link END,
    icon = CASE WHEN icon = '' THEN sqlc.arg(icon) ELSE icon END,
    etag = sqlc.arg(etag),
    last_modified = sqlc.arg(last_modified),
    last_fetched_at = CAST(sqlc.arg(last_fetched_at) AS TIMESTAMPTZ),
    next_fetch_at = CAST(sqlc.arg(next_fetch_at) AS TIMESTAMPTZ),
    last_error = '',
    consecutive_failures = 0,
    failing = FALSE,
    dedupe_anomaly = sqlc.arg(dedupe_anomaly),
    updated_at = CURRENT_TIMESTAMP
WHERE
    id = sqlc.arg(id)
RETURNING
    *;

-- RecordFeedSyncFailure records a sync error, increments failure count, marks
-- failing once past threshold, and sets the next backoff attempt while keeping
-- prior conditional-GET validators intact.
-- name: RecordFeedSyncFailure :one
UPDATE feeds
SET
    last_error = sqlc.arg(last_error),
    consecutive_failures = sqlc.arg(consecutive_failures),
    failing = sqlc.arg(failing),
    next_fetch_at = CAST(sqlc.arg(next_fetch_at) AS TIMESTAMPTZ),
    updated_at = CURRENT_TIMESTAMP
WHERE
    id = sqlc.arg(id)
RETURNING
    *;

-- FindFeedEntryByGuidOrHash checks whether a feed already has an entry with
-- the given GUID or non-empty content_hash so regenerated GUIDs do not insert
-- duplicates.
-- name: FindFeedEntryByGuidOrHash :one
SELECT
    id
FROM
    feed_entries
WHERE
    feed_id = sqlc.arg(feed_id)
    AND (
        guid = sqlc.arg(guid)
        OR (
            content_hash <> ''
            AND content_hash = sqlc.arg(content_hash)
        )
    )
ORDER BY
    id ASC
LIMIT
    1;

-- InsertFeedEntryIfAbsent stores a new entry when (feed_id, guid) is not yet
-- present, returning the inserted id or sql.ErrNoRows on conflict.
-- name: InsertFeedEntryIfAbsent :one
INSERT INTO feed_entries (
    feed_id,
    guid,
    url,
    title,
    author,
    published_at,
    fetched_at,
    content,
    content_hash
) VALUES (
    sqlc.arg(feed_id),
    sqlc.arg(guid),
    sqlc.arg(url),
    sqlc.arg(title),
    sqlc.arg(author),
    sqlc.arg(published_at),
    sqlc.arg(fetched_at),
    sqlc.arg(content),
    sqlc.arg(content_hash)
)
ON CONFLICT (feed_id, guid) DO NOTHING
RETURNING
    id;

-- InsertFeedEntryImage records a rewritten remote image URL under an entry's
-- deterministic proxy key.
-- name: InsertFeedEntryImage :exec
INSERT INTO feed_entry_images (
    entry_id,
    image_key,
    original_url
) VALUES (
    sqlc.arg(entry_id),
    sqlc.arg(image_key),
    sqlc.arg(original_url)
)
ON CONFLICT (entry_id, image_key) DO NOTHING;

-- PruneFeedEntriesByAge deletes entries older than cutoff for a feed while
-- exempting entries starred by any account.
-- name: PruneFeedEntriesByAge :execrows
DELETE FROM feed_entries
WHERE
    feed_id = sqlc.arg(feed_id)
    AND COALESCE(published_at, fetched_at) < CAST(sqlc.arg(cutoff) AS TIMESTAMPTZ)
    AND NOT EXISTS (
        SELECT
            1
        FROM
            feed_entry_states AS s
        WHERE
            s.entry_id = feed_entries.id
            AND s.starred = TRUE
    );

-- PruneFeedEntriesByCap deletes unstarred entries beyond the newest
-- max_entries unstarred entries for a feed while exempting starred entries.
-- name: PruneFeedEntriesByCap :execrows
DELETE FROM feed_entries
WHERE
    id IN (
        SELECT
            fe.id
        FROM
            feed_entries AS fe
        WHERE
            fe.feed_id = sqlc.arg(feed_id)
            AND NOT EXISTS (
                SELECT
                    1
                FROM
                    feed_entry_states AS s
                WHERE
                    s.entry_id = fe.id
                    AND s.starred = TRUE
            )
        ORDER BY
            COALESCE(fe.published_at, fe.fetched_at) DESC,
            fe.id DESC
        OFFSET
            CAST(sqlc.arg(max_entries) AS BIGINT)
    );

-- ListFeedEntries returns stored entries for a feed newest-first.
-- name: ListFeedEntries :many
SELECT
    *
FROM
    feed_entries
WHERE
    feed_id = sqlc.arg(feed_id)
ORDER BY
    COALESCE(published_at, fetched_at) DESC,
    id DESC;

-- ListFeedEntryImages returns proxy image mappings recorded for an entry.
-- name: ListFeedEntryImages :many
SELECT
    *
FROM
    feed_entry_images
WHERE
    entry_id = sqlc.arg(entry_id)
ORDER BY
    id ASC;

-- UpsertFeedEntryStarred sets an account's starred flag on an entry.
-- name: UpsertFeedEntryStarred :exec
INSERT INTO feed_entry_states (
    user_id,
    entry_id,
    starred,
    updated_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(entry_id),
    sqlc.arg(starred),
    CURRENT_TIMESTAMP
)
ON CONFLICT (user_id, entry_id) DO UPDATE
SET
    starred = EXCLUDED.starred,
    updated_at = CURRENT_TIMESTAMP;

-- CountUnreadByFeedForUser returns the unread entry count of each feed an
-- account sees and has not hidden (feed_viewers).
-- name: CountUnreadByFeedForUser :many
SELECT
    e.feed_id,
    CAST(COUNT(*) AS BIGINT) AS unread_count
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
    AND s.read_at IS NULL
GROUP BY
    e.feed_id
ORDER BY
    e.feed_id ASC;

-- CountUnreadForFeed returns the unread entry count for one feed user_id sees.
-- A hidden published feed counts nothing.
-- name: CountUnreadForFeed :one
SELECT
    CAST(COUNT(*) AS BIGINT) AS unread_count
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    f.id = sqlc.arg(feed_id)
    AND e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
    AND s.read_at IS NULL;

-- ListFeedEntriesForUser returns the entries of the feeds an account sees and
-- has not hidden (feed_viewers) with per-account read/starred state, ordered
-- newest-first.
-- name: ListFeedEntriesForUser :many
SELECT
    e.id,
    e.feed_id,
    e.guid,
    e.url,
    e.title,
    e.author,
    e.published_at,
    e.fetched_at,
    e.content,
    e.content_hash,
    s.read_at,
    CAST(COALESCE(s.starred, FALSE) AS BOOLEAN) AS starred
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
    AND (CAST(sqlc.narg(feed_id) AS BIGINT) IS NULL OR e.feed_id = CAST(sqlc.narg(feed_id) AS BIGINT))
    AND (CAST(sqlc.narg(folder) AS TEXT) IS NULL OR f.folder = CAST(sqlc.narg(folder) AS TEXT))
    AND (NOT CAST(sqlc.arg(unread_only) AS BOOLEAN) OR s.read_at IS NULL)
    AND (NOT CAST(sqlc.arg(starred_only) AS BOOLEAN) OR COALESCE(s.starred, FALSE) = TRUE)
ORDER BY
    COALESCE(e.published_at, e.fetched_at) DESC,
    e.id DESC
LIMIT
    CAST(sqlc.arg('limit') AS BIGINT)
OFFSET
    CAST(sqlc.arg('offset') AS BIGINT);

-- CountFeedEntriesForUser counts an account's entries matching the same filters
-- as ListFeedEntriesForUser.
-- name: CountFeedEntriesForUser :one
SELECT
    CAST(COUNT(*) AS BIGINT) AS total
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
    AND (CAST(sqlc.narg(feed_id) AS BIGINT) IS NULL OR e.feed_id = CAST(sqlc.narg(feed_id) AS BIGINT))
    AND (CAST(sqlc.narg(folder) AS TEXT) IS NULL OR f.folder = CAST(sqlc.narg(folder) AS TEXT))
    AND (NOT CAST(sqlc.arg(unread_only) AS BOOLEAN) OR s.read_at IS NULL)
    AND (NOT CAST(sqlc.arg(starred_only) AS BOOLEAN) OR COALESCE(s.starred, FALSE) = TRUE);

-- GetFeedEntryForUser returns one entry of a feed user_id sees with its
-- per-account read/starred state.
-- name: GetFeedEntryForUser :one
SELECT
    e.id,
    e.feed_id,
    e.guid,
    e.url,
    e.title,
    e.author,
    e.published_at,
    e.fetched_at,
    e.content,
    e.content_hash,
    s.read_at,
    CAST(COALESCE(s.starred, FALSE) AS BOOLEAN) AS starred
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.id = sqlc.arg(id)
    AND e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    );

-- GetFeedEntryState returns the current per-account read/starred state for an
-- entry of a feed user_id sees, returning sql.ErrNoRows when the entry is
-- missing or not visible to user_id.
-- name: GetFeedEntryState :one
SELECT
    e.id AS entry_id,
    e.feed_id,
    s.read_at,
    CAST(COALESCE(s.starred, FALSE) AS BOOLEAN) AS starred,
    s.updated_at
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.id = sqlc.arg(entry_id)
    AND e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    );

-- UpsertFeedEntryState sets an account's explicit read_at and starred state
-- for an entry.
-- name: UpsertFeedEntryState :one
INSERT INTO feed_entry_states (
    user_id,
    entry_id,
    read_at,
    starred,
    updated_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(entry_id),
    CAST(sqlc.narg(read_at) AS TIMESTAMPTZ),
    sqlc.arg(starred),
    CURRENT_TIMESTAMP
)
ON CONFLICT (user_id, entry_id) DO UPDATE
SET
    read_at = EXCLUDED.read_at,
    starred = EXCLUDED.starred,
    updated_at = CURRENT_TIMESTAMP
RETURNING
    user_id,
    entry_id,
    read_at,
    starred,
    updated_at;

-- ReconcileFeedEntryState merges an offline entry state update using #3719's
-- conflict rule (read wins over unread; starred wins over unstarred). Returns
-- sql.ErrNoRows when the entry does not exist or is not visible to user_id.
-- name: ReconcileFeedEntryState :one
INSERT INTO feed_entry_states (
    user_id,
    entry_id,
    read_at,
    starred,
    updated_at
)
SELECT
    sqlc.arg(user_id),
    e.id,
    CAST(sqlc.narg(read_at) AS TIMESTAMPTZ),
    CAST(sqlc.arg(starred) AS BOOLEAN),
    CURRENT_TIMESTAMP
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
WHERE
    e.id = sqlc.arg(entry_id)
    AND e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
ON CONFLICT (user_id, entry_id) DO UPDATE
SET
    read_at = COALESCE(feed_entry_states.read_at, EXCLUDED.read_at),
    starred = feed_entry_states.starred OR EXCLUDED.starred,
    updated_at = CASE
        WHEN (feed_entry_states.read_at IS NULL AND EXCLUDED.read_at IS NOT NULL)
            OR (NOT feed_entry_states.starred AND EXCLUDED.starred)
        THEN CURRENT_TIMESTAMP
        ELSE feed_entry_states.updated_at
    END
RETURNING
    user_id,
    entry_id,
    read_at,
    starred,
    updated_at;

-- MarkAllFeedEntriesRead marks matching unread entries read in a single
-- statement while preserving existing starred flags and read_at timestamps.
-- name: MarkAllFeedEntriesRead :execrows
INSERT INTO feed_entry_states (
    user_id,
    entry_id,
    read_at,
    starred,
    updated_at
)
SELECT
    sqlc.arg(user_id),
    e.id,
    CAST(sqlc.arg(read_at) AS TIMESTAMPTZ),
    FALSE,
    CURRENT_TIMESTAMP
FROM
    feed_entries AS e
INNER JOIN feeds AS f
    ON f.id = e.feed_id
LEFT JOIN feed_entry_states AS s
    ON s.entry_id = e.id
    AND s.user_id = sqlc.arg(user_id)
WHERE
    e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    )
    AND s.read_at IS NULL
    AND (CAST(sqlc.narg(feed_id) AS BIGINT) IS NULL OR e.feed_id = CAST(sqlc.narg(feed_id) AS BIGINT))
    AND (CAST(sqlc.narg(folder) AS TEXT) IS NULL OR f.folder = CAST(sqlc.narg(folder) AS TEXT))
    AND (CAST(sqlc.narg(before) AS TIMESTAMPTZ) IS NULL OR COALESCE(e.published_at, e.fetched_at) <= CAST(sqlc.narg(before) AS TIMESTAMPTZ))
ON CONFLICT (user_id, entry_id) DO UPDATE
SET
    read_at = COALESCE(feed_entry_states.read_at, EXCLUDED.read_at),
    updated_at = CASE
        WHEN feed_entry_states.read_at IS NULL THEN CURRENT_TIMESTAMP
        ELSE feed_entry_states.updated_at
    END
WHERE
    feed_entry_states.read_at IS NULL;

-- GetFeedEntryImageForUser returns one stored proxy image mapping of an entry
-- user_id sees, joining through feed_entries and feeds so no account (not even
-- an admin) can fetch another account's personal entry images.
-- name: GetFeedEntryImageForUser :one
SELECT
    img.id,
    img.entry_id,
    img.image_key,
    img.original_url
FROM
    feed_entry_images AS img
INNER JOIN feed_entries AS e
    ON e.id = img.entry_id
INNER JOIN feeds AS f
    ON f.id = e.feed_id
WHERE
    e.id = sqlc.arg(entry_id)
    AND img.image_key = sqlc.arg(image_key)
    AND e.feed_id IN (
        SELECT
            v.feed_id
        FROM
            feed_viewers AS v
        WHERE
            v.user_id = sqlc.arg(user_id)
            AND NOT v.hidden
    );

-- CountFeedEntries counts stored entries currently belonging to feed_id.
-- name: CountFeedEntries :one
SELECT
    CAST(COUNT(*) AS BIGINT) AS total
FROM
    feed_entries
WHERE
    feed_id = sqlc.arg(feed_id);

-- CountUserFeedsByNotifyMode counts personal subscriptions owned by user_id
-- using notify_mode. A published feed notifies nobody.
-- name: CountUserFeedsByNotifyMode :one
SELECT
    CAST(COUNT(*) AS BIGINT) AS total
FROM
    feeds
WHERE
    user_id = sqlc.arg(user_id)
    AND NOT EXISTS (
        SELECT
            1
        FROM
            feed_groups AS fg
        WHERE
            fg.feed_id = feeds.id
    )
    AND notify_mode = sqlc.arg(notify_mode);

-- CreateFeedNotificationBatch records an active batched notification for
-- newly synced feed entries (#3717).
-- name: CreateFeedNotificationBatch :one
INSERT INTO feed_notification_batches (
    user_id,
    mode,
    entry_count,
    feed_count,
    feed_id,
    feed_name,
    created_at
) VALUES (
    sqlc.arg(user_id),
    sqlc.arg(mode),
    sqlc.arg(entry_count),
    sqlc.arg(feed_count),
    CAST(sqlc.narg(feed_id) AS BIGINT),
    sqlc.arg(feed_name),
    CAST(sqlc.arg(created_at) AS TIMESTAMPTZ)
)
RETURNING
    *;

-- GetActiveFeedNotificationBatchByMode returns the newest active
-- notification batch for user_id and mode.
-- name: GetActiveFeedNotificationBatchByMode :one
SELECT
    *
FROM
    feed_notification_batches
WHERE
    user_id = sqlc.arg(user_id)
    AND mode = sqlc.arg(mode)
    AND dismissed_at IS NULL
ORDER BY
    created_at DESC,
    id DESC
LIMIT
    1;

-- UpdateFeedNotificationBatch coalesces new entry/feed counts into an
-- existing active notification batch (#3717).
-- name: UpdateFeedNotificationBatch :one
UPDATE feed_notification_batches
SET
    entry_count = sqlc.arg(entry_count),
    feed_count = sqlc.arg(feed_count),
    feed_id = CAST(sqlc.narg(feed_id) AS BIGINT),
    feed_name = sqlc.arg(feed_name),
    created_at = CAST(sqlc.arg(created_at) AS TIMESTAMPTZ)
WHERE
    id = sqlc.arg(id)
    AND user_id = sqlc.arg(user_id)
RETURNING
    *;

-- ListActiveFeedNotificationBatches lists active feed notification
-- batches for user_id newest-first (#3717).
-- name: ListActiveFeedNotificationBatches :many
SELECT
    *
FROM
    feed_notification_batches
WHERE
    user_id = sqlc.arg(user_id)
    AND dismissed_at IS NULL
ORDER BY
    created_at DESC,
    id DESC;

-- DismissFeedNotificationBatches marks matching active notification
-- batches for user_id as dismissed (#3717).
-- name: DismissFeedNotificationBatches :execrows
UPDATE feed_notification_batches
SET
    dismissed_at = CAST(sqlc.arg(dismissed_at) AS TIMESTAMPTZ)
WHERE
    user_id = sqlc.arg(user_id)
    AND dismissed_at IS NULL
    AND (CAST(sqlc.narg(feed_id) AS BIGINT) IS NULL OR feed_id = CAST(sqlc.narg(feed_id) AS BIGINT));

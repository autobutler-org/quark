-- Feeds published to groups (#5175): an admin publishes a feed to one or more
-- groups, everyone in any of them sees it, and each account can hide it for
-- itself. This is in the database because the feed, its entries and every
-- account's read and starred state already are; which groups a feed reaches
-- and who hid it are rows on that feed with nowhere else to live.
--
-- Published is derived, not stored: a feed is published while it has at
-- least one feed_groups row. Deleting a group cascades its rows away, so a
-- feed published only to that group is the publisher's personal feed again in
-- the same statement, with its entries and everyone's read state intact.
-- feeds keeps UNIQUE (user_id, url): the publisher cannot also hold a personal
-- subscription to an address they published, so an unpublish can never
-- collide with one.
--
-- Compatible with the previous release: feeds is unchanged and a published
-- row keeps its user_id (the publisher), so a release that predates this
-- migration reads a published feed as that admin's own subscription.
-- feed_groups, feed_hides and feed_viewers are new and it never reads them.
-- The one caveat mid-upgrade: since that release reads a published feed as
-- the publisher's personal feed, deleting it there, or deleting the publisher
-- there, removes it for everyone. Only an admin can do either, and only while
-- the rollout is in progress.
CREATE TABLE feed_groups (
    feed_id BIGINT NOT NULL REFERENCES feeds (id) ON DELETE CASCADE,
    group_id BIGINT NOT NULL REFERENCES groups (id) ON DELETE CASCADE,
    PRIMARY KEY (feed_id, group_id)
);

CREATE INDEX feed_groups_group_id_idx ON feed_groups (group_id);

CREATE TABLE feed_hides (
    user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    feed_id BIGINT NOT NULL REFERENCES feeds (id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, feed_id)
);

-- feed_viewers is the one visibility rule every per-account feed query joins
-- (sql/queries/feeds.sql): a row for each account and each feed it sees.
-- An account sees its own row, personal or published; a published feed when
-- it is an admin (admins manage every published feed); and a published feed
-- with a group it is in. Group membership is resolved as path access resolves
-- it (ListPathAccessForUser): a group_members row, or the built-in everyone
-- group, which holds every account without one. hidden only counts on a
-- published feed, so a feed unpublished back to its publisher shows again.
--
-- Each way in is its own arm of a UNION, so a filter on user_id or feed_id
-- reaches every arm on its own (feeds' UNIQUE (user_id, url) for the first),
-- and one account's visible feeds cost that account's rows rather than a
-- scan of every feed against every account. The per-account queries then
-- reach feed_entries through its feed_id index. UNION also leaves one row
-- per account and feed, however many ways in.

CREATE VIEW feed_viewers AS
SELECT
    a.user_id,
    a.feed_id,
    EXISTS (
        SELECT
            1
        FROM
            feed_groups AS fg
        WHERE
            fg.feed_id = a.feed_id
    ) AS published,
    CAST(
        EXISTS (
            SELECT
                1
            FROM
                feed_groups AS fg
            WHERE
                fg.feed_id = a.feed_id
        )
        AND EXISTS (
            SELECT
                1
            FROM
                feed_hides AS h
            WHERE
                h.feed_id = a.feed_id
                AND h.user_id = a.user_id
        )
    AS BOOLEAN) AS hidden
FROM
    (
        SELECT
            f.user_id,
            f.id AS feed_id
        FROM
            feeds AS f
        UNION
        SELECT
            u.id,
            fg.feed_id
        FROM
            feed_groups AS fg
            CROSS JOIN users AS u
        WHERE
            u.is_admin <> 0
        UNION
        SELECT
            gm.user_id,
            fg.feed_id
        FROM
            feed_groups AS fg
            JOIN group_members AS gm ON gm.group_id = fg.group_id
        UNION
        SELECT
            u.id,
            fg.feed_id
        FROM
            feed_groups AS fg
            JOIN groups AS g ON g.id = fg.group_id
            CROSS JOIN users AS u
        WHERE
            g.name = 'everyone'
            AND g.builtin = 1
    ) AS a;

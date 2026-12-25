-- Comments and reactions on photos in shared albums (#4182). Every row hangs
-- off a photo_album_items row; callers resolve the caller's role on the album
-- (albums.ResolveAlbumAccess) before running any of these.

-- GetPhotoCommentItem finds one album item by id within an album, so an item
-- id from another album never resolves.
-- name: GetPhotoCommentItem :one
SELECT
    *
FROM
    photo_album_items
WHERE
    id = sqlc.arg(id)
    AND album_id = sqlc.arg(album_id);

-- ListPhotoComments lists a photo's comments oldest first, each with its
-- author's username.
-- name: ListPhotoComments :many
SELECT
    c.id,
    c.album_item_id,
    c.user_id,
    c.body,
    c.created_at,
    c.edited_at,
    u.username
FROM
    photo_comments c
    JOIN users u ON u.id = c.user_id
WHERE
    c.album_item_id = sqlc.arg(album_item_id)
ORDER BY
    c.id;

-- name: CreatePhotoComment :one
INSERT INTO
    photo_comments (album_item_id, user_id, body)
VALUES
    (
        sqlc.arg(album_item_id),
        sqlc.arg(user_id),
        sqlc.arg(body)
    )
RETURNING *;

-- GetPhotoComment finds one comment on one album item.
-- name: GetPhotoComment :one
SELECT
    *
FROM
    photo_comments
WHERE
    id = sqlc.arg(id)
    AND album_item_id = sqlc.arg(album_item_id);

-- UpdatePhotoCommentBody replaces a comment's text. Only its author's row
-- matches, so nobody edits another account's words.
-- name: UpdatePhotoCommentBody :one
UPDATE photo_comments
SET
    body = sqlc.arg(body),
    edited_at = CURRENT_TIMESTAMP
WHERE
    id = sqlc.arg(id)
    AND album_item_id = sqlc.arg(album_item_id)
    AND user_id = sqlc.arg(user_id)
RETURNING *;

-- name: DeletePhotoComment :execrows
DELETE FROM photo_comments
WHERE
    id = sqlc.arg(id)
    AND album_item_id = sqlc.arg(album_item_id);

-- ListPhotoCommentReactions lists who reacted to a photo, oldest first.
-- name: ListPhotoCommentReactions :many
SELECT
    r.user_id,
    r.reaction,
    r.created_at,
    u.username
FROM
    photo_comment_reactions r
    JOIN users u ON u.id = r.user_id
WHERE
    r.album_item_id = sqlc.arg(album_item_id)
ORDER BY
    r.created_at,
    r.user_id;

-- UpsertPhotoCommentReaction sets an account's one reaction on a photo,
-- replacing the one it had.
-- name: UpsertPhotoCommentReaction :exec
INSERT INTO
    photo_comment_reactions (album_item_id, user_id, reaction)
VALUES
    (
        sqlc.arg(album_item_id),
        sqlc.arg(user_id),
        sqlc.arg(reaction)
    )
ON CONFLICT (album_item_id, user_id) DO UPDATE
SET
    reaction = EXCLUDED.reaction,
    created_at = CURRENT_TIMESTAMP;

-- name: DeletePhotoCommentReaction :execrows
DELETE FROM photo_comment_reactions
WHERE
    album_item_id = sqlc.arg(album_item_id)
    AND user_id = sqlc.arg(user_id);

-- MarkPhotoCommentsSeen records that an account has looked at a photo's
-- comments now, which clears them from its "new comments" count.
-- name: MarkPhotoCommentsSeen :exec
INSERT INTO
    photo_comment_reads (album_item_id, user_id)
VALUES
    (sqlc.arg(album_item_id), sqlc.arg(user_id))
ON CONFLICT (album_item_id, user_id) DO UPDATE
SET
    seen_at = CURRENT_TIMESTAMP;

-- ListPhotoCommentSummaries counts, for every item of an album that has a
-- comment or a reaction, its comments, its reactions, and the comments other
-- accounts wrote since the caller last looked (or, for a recipient who never
-- looked, since the album was shared with them). The caller filters the rows
-- to the photos the account can see.
-- name: ListPhotoCommentSummaries :many
SELECT
    i.id,
    i.device_serial,
    i.rel_path,
    (
        SELECT
            COUNT(*)
        FROM
            photo_comments c
        WHERE
            c.album_item_id = i.id
    ) AS comment_count,
    (
        SELECT
            COUNT(*)
        FROM
            photo_comment_reactions r
        WHERE
            r.album_item_id = i.id
    ) AS reaction_count,
    (
        SELECT
            COUNT(*)
        FROM
            photo_comments c
        WHERE
            c.album_item_id = i.id
            AND c.user_id <> sqlc.arg(user_id)
            AND c.created_at > COALESCE(rd.seen_at, s.created_at, CAST('-infinity' AS TIMESTAMPTZ))
    ) AS unseen_count
FROM
    photo_album_items i
    LEFT JOIN photo_album_shares s ON s.album_id = i.album_id
    AND s.user_id = sqlc.arg(user_id)
    LEFT JOIN photo_comment_reads rd ON rd.album_item_id = i.id
    AND rd.user_id = sqlc.arg(user_id)
WHERE
    i.album_id = sqlc.arg(album_id)
    AND (
        EXISTS (
            SELECT
                1
            FROM
                photo_comments c
            WHERE
                c.album_item_id = i.id
        )
        OR EXISTS (
            SELECT
                1
            FROM
                photo_comment_reactions r
            WHERE
                r.album_item_id = i.id
        )
    )
ORDER BY
    i.id;

-- ListUnseenPhotoCommentCounts counts, per album, the comments other accounts
-- wrote that the caller has not looked at, for the notifications bell. It
-- covers ordinary albums the caller owns and albums an active account shares
-- with the caller, and leaves out photos the album's owner, or the caller,
-- keeps private. It returns counts and album names only, never comment text.
-- name: ListUnseenPhotoCommentCounts :many
SELECT
    pa.id AS album_id,
    pa.name AS album_name,
    COUNT(*) AS comment_count
FROM
    photo_comments c
    JOIN photo_album_items i ON i.id = c.album_item_id
    JOIN photo_albums pa ON pa.id = i.album_id
    JOIN users owner ON owner.id = pa.user_id
    LEFT JOIN photo_album_shares s ON s.album_id = pa.id
    AND s.user_id = sqlc.arg(user_id)
    LEFT JOIN photo_comment_reads rd ON rd.album_item_id = i.id
    AND rd.user_id = sqlc.arg(user_id)
WHERE
    c.user_id <> sqlc.arg(user_id)
    AND pa.smart_type IS NULL
    AND pa.rules IS NULL
    AND (
        pa.user_id = sqlc.arg(user_id)
        OR (
            s.user_id IS NOT NULL
            AND owner.status = 'active'
        )
    )
    AND c.created_at > COALESCE(rd.seen_at, s.created_at, CAST('-infinity' AS TIMESTAMPTZ))
    AND NOT EXISTS (
        SELECT
            1
        FROM
            photo_visibility v
        WHERE
            v.user_id IN (pa.user_id, sqlc.arg(user_id))
            AND v.state = 'private'
            AND v.device_serial = i.device_serial
            AND v.rel_path = i.rel_path
    )
GROUP BY
    pa.id,
    pa.name
ORDER BY
    pa.id;

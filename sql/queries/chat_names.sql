-- Chat nicknames and per-chat labels (#5386).

-- LockChatNames serializes every write that has to keep usernames, nicknames
-- and anonymous channels' aliases apart, until the transaction ends. They sit
-- in different tables, so no constraint can. It is the last lock a
-- transaction takes.
-- name: LockChatNames :exec
SELECT pg_advisory_xact_lock(
    hashtext(current_schema() || ':chat-names'),
    0
);

-- ListChatNicknames is every active account that has a nickname.
-- name: ListChatNicknames :many
SELECT
    n.user_id,
    u.username,
    n.nickname
FROM
    chat_nicknames AS n
    JOIN users AS u ON u.id = n.user_id
WHERE
    u.status = 'active'
ORDER BY
    n.user_id;

-- ChatNicknameKeyExists is whether some account's nickname folds to name_key.
-- name: ChatNicknameKeyExists :one
SELECT
    EXISTS (
        SELECT
            1
        FROM
            chat_nicknames
        WHERE
            name_key = sqlc.arg(name_key)
    );

-- ListNamesUserMayNotTake is every name account user_id can't have as its
-- nickname: everyone else's username, whatever their account's status, every
-- username an invitation holds, and every alias in an anonymous channel. The
-- caller compares them folded, which SQL can't do the same way in every
-- locale.
-- name: ListNamesUserMayNotTake :many
SELECT
    username AS name
FROM
    users
WHERE
    users.id <> sqlc.arg(user_id)
UNION
SELECT
    username
FROM
    user_invitations
WHERE
    expires_at > sqlc.arg(now)
UNION
SELECT
    alias
FROM
    chat_channel_pseudonyms;

-- SetChatNickname gives an account its nickname. One another account holds is
-- a unique violation.
-- name: SetChatNickname :exec
INSERT INTO
    chat_nicknames (user_id, nickname, name_key)
VALUES
    (sqlc.arg(user_id), sqlc.arg(nickname), sqlc.arg(name_key)) ON CONFLICT (user_id) DO
UPDATE
SET
    nickname = excluded.nickname,
    name_key = excluded.name_key;

-- name: DeleteChatNickname :execrows
DELETE FROM chat_nicknames
WHERE
    user_id = sqlc.arg(user_id);

-- ListChatChannelLabels is a channel's labels. An anonymous channel has none,
-- and would show none if a row got in.
-- name: ListChatChannelLabels :many
SELECT
    l.user_id,
    l.label
FROM
    chat_channel_labels AS l
    JOIN chat_channels AS c ON c.id = l.channel_id
WHERE
    l.channel_id = sqlc.arg(channel_id)
    AND c.anonymous = 0
ORDER BY
    l.user_id;

-- name: SetChatChannelLabel :exec
INSERT INTO
    chat_channel_labels (channel_id, user_id, label)
VALUES
    (sqlc.arg(channel_id), sqlc.arg(user_id), sqlc.arg(label)) ON CONFLICT (channel_id, user_id) DO
UPDATE
SET
    label = excluded.label;

-- name: DeleteChatChannelLabel :execrows
DELETE FROM chat_channel_labels
WHERE
    channel_id = sqlc.arg(channel_id)
    AND user_id = sqlc.arg(user_id);

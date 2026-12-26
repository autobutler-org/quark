-- Household chat admin queries (#3555, #5552).
-- Privacy guardrails: direct messages (kind = 'dm'), message ciphertexts, and
-- private read markers are never queried or exposed here.

-- ListChatAdminChannelStorage lists every named channel on the Quark with its
-- live message count, message ciphertext bytes, and attachment bytes (#5552).
-- Direct messages are excluded.
-- name: ListChatAdminChannelStorage :many
SELECT
    chat_channels.id,
    chat_channels.name,
    chat_channels.is_default,
    chat_channels.anonymous,
    chat_channels.created_at,
    CAST(CASE WHEN NOT EXISTS (
        SELECT
            1
        FROM
            chat_channel_members AS everyone_rows
            JOIN groups ON groups.id = everyone_rows.group_id
        WHERE
            everyone_rows.channel_id = chat_channels.id
            AND groups.name = 'everyone'
            AND groups.builtin = 1
    ) THEN 1 ELSE 0 END AS BIGINT) AS is_private,
    CAST(COALESCE(msg_totals.message_count, 0) AS BIGINT) AS message_count,
    CAST(COALESCE(msg_totals.ciphertext_bytes, 0) AS BIGINT) AS ciphertext_bytes,
    CAST(COALESCE(att_totals.attachment_count, 0) AS BIGINT) AS attachment_count,
    CAST(COALESCE(att_totals.attachment_bytes, 0) AS BIGINT) AS attachment_bytes
FROM
    chat_channels
    LEFT JOIN (
        SELECT
            channel_id,
            COUNT(*) AS message_count,
            COALESCE(SUM(octet_length(ciphertext)), 0) AS ciphertext_bytes
        FROM
            chat_messages
        WHERE
            deleted_at IS NULL
        GROUP BY
            channel_id
    ) AS msg_totals ON msg_totals.channel_id = chat_channels.id
    LEFT JOIN (
        SELECT
            channel_id,
            COUNT(*) AS attachment_count,
            COALESCE(SUM(byte_size), 0) AS attachment_bytes
        FROM
            chat_attachments
        GROUP BY
            channel_id
    ) AS att_totals ON att_totals.channel_id = chat_channels.id
WHERE
    chat_channels.kind = 'channel'
ORDER BY
    chat_channels.is_default DESC,
    chat_channels.area_position ASC,
    LOWER(chat_channels.name),
    chat_channels.id;

-- ListChatAdminActiveMembers lists every active account on the Quark with how
-- many non-default named channels it holds a direct membership row on (#5552).
-- Direct messages are excluded.
-- name: ListChatAdminActiveMembers :many
SELECT
    users.id AS user_id,
    users.username,
    CAST(COUNT(chat_channels.id) AS BIGINT) AS direct_channel_count
FROM
    users
    LEFT JOIN chat_channel_members ON chat_channel_members.user_id = users.id
    LEFT JOIN chat_channels ON chat_channels.id = chat_channel_members.channel_id
        AND chat_channels.kind = 'channel'
        AND chat_channels.is_default = 0
WHERE
    users.status = 'active'
GROUP BY
    users.id,
    users.username
ORDER BY
    LOWER(users.username),
    users.id;

-- ListChatAdminEventsBefore pages system events across named channels, newest
-- first, before event id before (#5552). Direct messages are excluded.
-- name: ListChatAdminEventsBefore :many
SELECT
    chat_channel_events.id,
    chat_channel_events.channel_id,
    chat_channels.name AS channel_name,
    chat_channels.anonymous AS channel_anonymous,
    chat_channel_events.kind,
    chat_channel_events.actor_id,
    CAST(COALESCE(users.username, '') AS TEXT) AS actor_username,
    chat_channel_events.payload,
    chat_channel_events.signature,
    chat_channel_events.created_at
FROM
    chat_channel_events
    JOIN chat_channels ON chat_channels.id = chat_channel_events.channel_id
    LEFT JOIN users ON users.id = chat_channel_events.actor_id
WHERE
    chat_channels.kind = 'channel'
    AND chat_channel_events.id < sqlc.arg(before)
ORDER BY
    chat_channel_events.id DESC
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- DeleteChatChannelEventsOlderThan trims system events older than cutoff so
-- household activity metadata retention stays bounded (#5552).
-- name: DeleteChatChannelEventsOlderThan :execrows
DELETE FROM chat_channel_events
WHERE created_at < sqlc.arg(cutoff);

-- ListUserDirectNonDefaultChatChannels lists every non-default named channel
-- where user_id holds a direct membership row (#5552), ordered by channel id
-- for deterministic lock ordering.
-- name: ListUserDirectNonDefaultChatChannels :many
SELECT
    chat_channels.id,
    chat_channels.name,
    chat_channels.anonymous
FROM
    chat_channel_members
    JOIN chat_channels ON chat_channels.id = chat_channel_members.channel_id
WHERE
    chat_channel_members.user_id = sqlc.arg(user_id)
    AND chat_channels.kind = 'channel'
    AND chat_channels.is_default = 0
ORDER BY
    chat_channels.id;

-- DeleteUserChatKeyGrantsInChannel drops every key grant sealed to an account
-- on one channel (#5552).
-- name: DeleteUserChatKeyGrantsInChannel :exec
DELETE FROM chat_key_grants
WHERE channel_id = sqlc.arg(channel_id) AND user_id = sqlc.arg(user_id);

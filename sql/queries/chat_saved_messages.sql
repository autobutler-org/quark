-- Chat saved messages (#3562): each account's private list. Every query is
-- scoped to one account; none lists another's saves.

-- SaveChatMessage adds a message to an account's list. Saving one already
-- there changes no row.
-- name: SaveChatMessage :execrows
INSERT INTO chat_saved_messages (user_id, message_id)
VALUES (sqlc.arg(user_id), sqlc.arg(message_id))
ON CONFLICT (user_id, message_id) DO NOTHING;

-- name: UnsaveChatMessage :execrows
DELETE FROM chat_saved_messages WHERE user_id = sqlc.arg(user_id) AND message_id = sqlc.arg(message_id);

-- DeleteChatSavedMessagesByMessage drops a message from every list it is on,
-- when it is deleted for everyone.
-- name: DeleteChatSavedMessagesByMessage :exec
DELETE FROM chat_saved_messages WHERE message_id = sqlc.arg(message_id);

-- DeleteChatSavedMessagesInChannel drops a channel's messages from one
-- account's list, when the account leaves the channel.
-- name: DeleteChatSavedMessagesInChannel :exec
DELETE FROM chat_saved_messages
WHERE
    user_id = sqlc.arg(user_id)
    AND message_id IN (
        SELECT
            chat_messages.id
        FROM
            chat_messages
        WHERE
            chat_messages.channel_id = sqlc.arg(channel_id)
    );

-- ListChatSavedMessagesBefore pages an account's live saved messages, most
-- recently saved first, from the save before the given id. chatutil drops
-- the ones the account no longer reads.
-- name: ListChatSavedMessagesBefore :many
SELECT
    chat_saved_messages.id AS saved_id,
    chat_saved_messages.saved_at,
    sqlc.embed(chat_messages)
FROM
    chat_saved_messages
    JOIN chat_messages ON chat_messages.id = chat_saved_messages.message_id
WHERE
    chat_saved_messages.user_id = sqlc.arg(user_id)
    AND chat_saved_messages.id < sqlc.arg(before)
    AND chat_messages.deleted_at IS NULL
ORDER BY
    chat_saved_messages.id DESC
LIMIT
    CAST(sqlc.arg('limit') AS BIGINT);

-- ListChatSavedMessageIDsBetween gives which of a page of a channel's
-- messages, first through last by id, an account has saved.
-- name: ListChatSavedMessageIDsBetween :many
SELECT
    chat_saved_messages.message_id
FROM
    chat_saved_messages
    JOIN chat_messages ON chat_messages.id = chat_saved_messages.message_id
WHERE
    chat_saved_messages.user_id = sqlc.arg(user_id)
    AND chat_messages.channel_id = sqlc.arg(channel_id)
    AND chat_saved_messages.message_id BETWEEN sqlc.arg(first_id) AND sqlc.arg(last_id)
ORDER BY
    chat_saved_messages.message_id;

-- Chat pinned messages (#5497): each channel's shared list of up to 25
-- standing messages. The Quark stores only which message, who pinned it, and
-- when; the message's ciphertext stays sealed as its author's client wrote it.

-- LockChatChannelForPins locks one channel's row so concurrent pin requests
-- serialize against MaxPinsPerChannel.
-- name: LockChatChannelForPins :one
SELECT
    id
FROM
    chat_channels
WHERE
    id = sqlc.arg(channel_id)
FOR UPDATE;

-- ChatMessageIsPinned reports whether a message is currently pinned in a
-- channel.
-- name: ChatMessageIsPinned :one
SELECT
    EXISTS (
        SELECT
            1
        FROM
            chat_pinned_messages
        WHERE
            channel_id = sqlc.arg(channel_id)
            AND message_id = sqlc.arg(message_id)
    );

-- CountChatPinnedMessages counts a channel's live pinned messages.
-- name: CountChatPinnedMessages :one
SELECT
    COUNT(*)
FROM
    chat_pinned_messages
    JOIN chat_messages ON chat_messages.id = chat_pinned_messages.message_id
WHERE
    chat_pinned_messages.channel_id = sqlc.arg(channel_id)
    AND chat_messages.deleted_at IS NULL;

-- PinChatMessage pins a message in its channel. Re-pinning one already there
-- leaves its row untouched and changes 0 rows.
-- name: PinChatMessage :execrows
INSERT INTO chat_pinned_messages (channel_id, message_id, pinned_by)
VALUES (sqlc.arg(channel_id), sqlc.arg(message_id), sqlc.arg(pinned_by))
ON CONFLICT (channel_id, message_id) DO NOTHING;

-- UnpinChatMessage removes a message from its channel's pin list.
-- name: UnpinChatMessage :execrows
DELETE FROM chat_pinned_messages
WHERE
    channel_id = sqlc.arg(channel_id)
    AND message_id = sqlc.arg(message_id);

-- DeleteChatPinnedMessagesByMessage drops a message from its channel's pin
-- list when it is deleted for everyone, freeing its cap slot.
-- name: DeleteChatPinnedMessagesByMessage :execrows
DELETE FROM chat_pinned_messages
WHERE
    message_id = sqlc.arg(message_id);

-- GetChatPinnedMessage reads one live pinned message in a channel.
-- name: GetChatPinnedMessage :one
SELECT
    chat_pinned_messages.pinned_at,
    chat_pinned_messages.pinned_by,
    CAST(COALESCE(users.username, '') AS TEXT) AS pinned_by_name,
    sqlc.embed(chat_messages)
FROM
    chat_pinned_messages
    JOIN chat_messages ON chat_messages.id = chat_pinned_messages.message_id
    LEFT JOIN users ON users.id = chat_pinned_messages.pinned_by
WHERE
    chat_pinned_messages.channel_id = sqlc.arg(channel_id)
    AND chat_pinned_messages.message_id = sqlc.arg(message_id)
    AND chat_messages.deleted_at IS NULL;

-- ListChatPinnedMessages lists a channel's live pinned messages from a key
-- version onward, most recently pinned first.
-- name: ListChatPinnedMessages :many
SELECT
    chat_pinned_messages.pinned_at,
    chat_pinned_messages.pinned_by,
    CAST(COALESCE(users.username, '') AS TEXT) AS pinned_by_name,
    sqlc.embed(chat_messages)
FROM
    chat_pinned_messages
    JOIN chat_messages ON chat_messages.id = chat_pinned_messages.message_id
    LEFT JOIN users ON users.id = chat_pinned_messages.pinned_by
WHERE
    chat_pinned_messages.channel_id = sqlc.arg(channel_id)
    AND chat_messages.deleted_at IS NULL
    AND chat_messages.key_version >= sqlc.arg(key_version)
ORDER BY
    chat_pinned_messages.pinned_at DESC,
    chat_pinned_messages.message_id DESC;

-- ListChatPinnedMessageIDsBetween gives which of a page of a channel's
-- messages, first through last by id, are pinned.
-- name: ListChatPinnedMessageIDsBetween :many
SELECT
    chat_pinned_messages.message_id
FROM
    chat_pinned_messages
    JOIN chat_messages ON chat_messages.id = chat_pinned_messages.message_id
WHERE
    chat_pinned_messages.channel_id = sqlc.arg(channel_id)
    AND chat_messages.deleted_at IS NULL
    AND chat_pinned_messages.message_id BETWEEN sqlc.arg(first_id) AND sqlc.arg(last_id)
ORDER BY
    chat_pinned_messages.message_id;

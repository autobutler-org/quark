-- Chat channel resources (#5537): each channel's shared list of up to 25
-- standing household links. The Quark stores only sealed ciphertext, nonce,
-- key version, optional Ed25519 signature, who attached it, and when — zero
-- plaintext paths, album IDs, or titles.

-- CountChatChannelResources counts a channel's standing resources.
-- name: CountChatChannelResources :one
SELECT
    COUNT(*)
FROM
    chat_channel_resources
WHERE
    channel_id = sqlc.arg(channel_id);

-- CreateChatChannelResource inserts one sealed channel resource.
-- name: CreateChatChannelResource :one
INSERT INTO chat_channel_resources (
    channel_id,
    added_by,
    key_version,
    ciphertext,
    nonce,
    signature,
    signing_pub_key
)
VALUES (
    sqlc.arg(channel_id),
    sqlc.arg(added_by),
    sqlc.arg(key_version),
    sqlc.arg(ciphertext),
    sqlc.arg(nonce),
    sqlc.arg(signature),
    sqlc.arg(signing_pub_key)
)
RETURNING id;

-- GetChatChannelResource reads one channel resource with its attacher's
-- username.
-- name: GetChatChannelResource :one
SELECT
    chat_channel_resources.id,
    chat_channel_resources.channel_id,
    chat_channel_resources.added_by,
    CAST(COALESCE(users.username, '') AS TEXT) AS added_by_name,
    chat_channel_resources.key_version,
    chat_channel_resources.ciphertext,
    chat_channel_resources.nonce,
    chat_channel_resources.signature,
    chat_channel_resources.signing_pub_key,
    chat_channel_resources.created_at
FROM
    chat_channel_resources
    LEFT JOIN users ON users.id = chat_channel_resources.added_by
WHERE
    chat_channel_resources.channel_id = sqlc.arg(channel_id)
    AND chat_channel_resources.id = sqlc.arg(id);

-- ListChatChannelResources lists a channel's standing resources, most recently
-- attached first.
-- name: ListChatChannelResources :many
SELECT
    chat_channel_resources.id,
    chat_channel_resources.channel_id,
    chat_channel_resources.added_by,
    CAST(COALESCE(users.username, '') AS TEXT) AS added_by_name,
    chat_channel_resources.key_version,
    chat_channel_resources.ciphertext,
    chat_channel_resources.nonce,
    chat_channel_resources.signature,
    chat_channel_resources.signing_pub_key,
    chat_channel_resources.created_at
FROM
    chat_channel_resources
    LEFT JOIN users ON users.id = chat_channel_resources.added_by
WHERE
    chat_channel_resources.channel_id = sqlc.arg(channel_id)
ORDER BY
    chat_channel_resources.created_at DESC,
    chat_channel_resources.id DESC;

-- DeleteChatChannelResource removes one resource row from a channel without
-- touching any underlying file or album.
-- name: DeleteChatChannelResource :execrows
DELETE FROM chat_channel_resources
WHERE
    channel_id = sqlc.arg(channel_id)
    AND id = sqlc.arg(id);

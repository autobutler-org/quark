-- Local system notices in chat (#3566, #5550): server-originated household
-- status records stored outside chat_messages and explicitly served as
-- unencrypted system notices to channel readers.

-- GetDefaultChatChannel returns the household's default general channel.
-- name: GetDefaultChatChannel :one
SELECT *
FROM chat_channels
WHERE is_default = 1
ORDER BY id
LIMIT 1;

-- CreateChatSystemNotice inserts one local system notice into a channel.
-- name: CreateChatSystemNotice :one
INSERT INTO chat_system_notices (
    channel_id,
    category,
    dedupe_key,
    summary,
    created_at
)
VALUES (
    sqlc.arg(channel_id),
    sqlc.arg(category),
    sqlc.arg(dedupe_key),
    sqlc.arg(summary),
    sqlc.arg(created_at)
)
RETURNING *;

-- ListChatSystemNoticesBefore pages a channel's system notices backward from
-- before, newest first.
-- name: ListChatSystemNoticesBefore :many
SELECT *
FROM chat_system_notices
WHERE channel_id = sqlc.arg(channel_id)
  AND id < sqlc.arg(before)
ORDER BY id DESC
LIMIT CAST(sqlc.arg('limit') AS BIGINT);

-- ExistsRecentChatSystemNotice checks whether a notice with the same category
-- and non-empty dedupe_key was posted to the channel at or after since.
-- name: ExistsRecentChatSystemNotice :one
SELECT EXISTS (
    SELECT 1
    FROM chat_system_notices
    WHERE channel_id = sqlc.arg(channel_id)
      AND category = sqlc.arg(category)
      AND dedupe_key = sqlc.arg(dedupe_key)
      AND created_at >= sqlc.arg(since)
);

-- CountRecentChatSystemNotices counts notices posted to a channel at or after
-- since, for hourly flood protection.
-- name: CountRecentChatSystemNotices :one
SELECT COUNT(*)
FROM chat_system_notices
WHERE channel_id = sqlc.arg(channel_id)
  AND created_at >= sqlc.arg(since);

-- DeleteChatSystemNoticesOlderThan deletes system notices older than cutoff
-- across every channel.
-- name: DeleteChatSystemNoticesOlderThan :execrows
DELETE FROM chat_system_notices
WHERE created_at < sqlc.arg(cutoff);

-- DeleteChannelSystemNoticesOlderThan deletes system notices in one channel
-- older than cutoff, honoring per-channel auto-delete periods shorter than
-- the global notice retention window.
-- name: DeleteChannelSystemNoticesOlderThan :execrows
DELETE FROM chat_system_notices
WHERE channel_id = sqlc.arg(channel_id)
  AND created_at < sqlc.arg(cutoff);

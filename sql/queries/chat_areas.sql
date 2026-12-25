-- GetChatServerID returns the Quark's single chat server id.
-- name: GetChatServerID :one
SELECT id FROM chat_servers ORDER BY id LIMIT 1;

-- LockChatServerForAreas locks the Quark's chat server row so concurrent area
-- creates and reorders assign contiguous, deterministic positions (#5535).
-- name: LockChatServerForAreas :one
SELECT id FROM chat_servers ORDER BY id LIMIT 1 FOR UPDATE;

-- UserHasChatChannelPermission reports whether an account holds every bit of
-- perm_mask on at least one named channel on the server, directly, through a
-- group, or through everyone (#3560, #5535).
-- name: UserHasChatChannelPermission :one
SELECT EXISTS (
    SELECT 1
    FROM chat_channels
    WHERE chat_channels.server_id = sqlc.arg(server_id)
      AND chat_channels.kind = 'channel'
      AND (
          COALESCE((
              SELECT BIT_OR(chat_channel_members.permissions)
              FROM chat_channel_members
              WHERE chat_channel_members.channel_id = chat_channels.id
                AND (
                    chat_channel_members.user_id = sqlc.arg(user_id)
                    OR chat_channel_members.group_id IN (
                        SELECT group_id
                        FROM group_members
                        WHERE group_members.user_id = sqlc.arg(user_id)
                    )
                    OR chat_channel_members.group_id IN (
                        SELECT id
                        FROM groups
                        WHERE name = 'everyone' AND builtin = 1
                    )
                )
          ), 0) & sqlc.arg(perm_mask)
      ) = sqlc.arg(perm_mask)
);

-- ListChatChannelAreas lists every area on a chat server in display order.
-- name: ListChatChannelAreas :many
SELECT
    chat_channel_areas.id,
    chat_channel_areas.server_id,
    chat_channel_areas.name,
    chat_channel_areas.position,
    chat_channel_areas.created_at
FROM chat_channel_areas
WHERE chat_channel_areas.server_id = sqlc.arg(server_id)
ORDER BY chat_channel_areas.position ASC, chat_channel_areas.id ASC;

-- ListVisibleChatChannelAreasForUser lists only areas on a chat server that
-- hold at least one named channel visible to user_id (#3560, #5535).
-- name: ListVisibleChatChannelAreasForUser :many
SELECT
    chat_channel_areas.id,
    chat_channel_areas.server_id,
    chat_channel_areas.name,
    chat_channel_areas.position,
    chat_channel_areas.created_at
FROM chat_channel_areas
WHERE chat_channel_areas.server_id = sqlc.arg(server_id)
  AND EXISTS (
      SELECT 1
      FROM chat_channels
      JOIN chat_channel_members ON chat_channel_members.channel_id = chat_channels.id
      WHERE chat_channels.area_id = chat_channel_areas.id
        AND chat_channels.kind = 'channel'
        AND (
            chat_channel_members.user_id = sqlc.arg(user_id)
            OR chat_channel_members.group_id IN (
                SELECT group_id
                FROM group_members
                WHERE group_members.user_id = sqlc.arg(user_id)
            )
            OR chat_channel_members.group_id IN (
                SELECT id
                FROM groups
                WHERE name = 'everyone' AND builtin = 1
            )
        )
  )
ORDER BY chat_channel_areas.position ASC, chat_channel_areas.id ASC;

-- name: GetChatChannelArea :one
SELECT *
FROM chat_channel_areas
WHERE id = sqlc.arg(id)
LIMIT 1;

-- CreateChatChannelArea appends a new area at the next position on server_id.
-- name: CreateChatChannelArea :one
INSERT INTO chat_channel_areas (server_id, name, position)
VALUES (
    sqlc.arg(server_id),
    sqlc.arg(name),
    COALESCE((
        SELECT MAX(existing.position) + 1
        FROM chat_channel_areas AS existing
        WHERE existing.server_id = sqlc.arg(server_id)
    ), 0)
)
RETURNING *;

-- name: RenameChatChannelArea :one
UPDATE chat_channel_areas
SET name = sqlc.arg(name)
WHERE id = sqlc.arg(id)
RETURNING *;

-- name: SetChatChannelAreaPosition :exec
UPDATE chat_channel_areas
SET position = sqlc.arg(position)
WHERE id = sqlc.arg(id) AND server_id = sqlc.arg(server_id);

-- ResetChatChannelsAreaPosition resets area_position on channels in an area
-- before the area is deleted so ungrouped channels revert cleanly to 0.
-- name: ResetChatChannelsAreaPosition :exec
UPDATE chat_channels
SET area_position = 0
WHERE area_id = sqlc.arg(area_id);

-- name: DeleteChatChannelArea :execrows
DELETE FROM chat_channel_areas
WHERE id = sqlc.arg(id);

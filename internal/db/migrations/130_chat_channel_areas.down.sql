DROP INDEX IF EXISTS idx_chat_channels_area_order;

ALTER TABLE chat_channels
    DROP COLUMN IF EXISTS area_position,
    DROP COLUMN IF EXISTS area_id;

DROP INDEX IF EXISTS idx_chat_channel_areas_server_order;

DROP INDEX IF EXISTS idx_chat_channel_areas_server_name;

DROP TABLE IF EXISTS chat_channel_areas;

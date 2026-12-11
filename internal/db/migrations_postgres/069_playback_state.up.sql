-- The PostgreSQL half of 069_playback_state: move video playback state out of
-- vfs_metadata into its own table, then drop vfs_metadata (#4602).
CREATE TABLE playback_state (
    user_id       BIGINT NOT NULL,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    position_ms   BIGINT NOT NULL DEFAULT 0,
    duration_ms   BIGINT NOT NULL DEFAULT 0,
    watched       BOOLEAN NOT NULL DEFAULT FALSE,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, device_serial, rel_path)
);

INSERT INTO playback_state (user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at)
SELECT
    CAST(SUBSTR(key, 10) AS BIGINT),
    CASE
        WHEN namespace = 'files' THEN ''
        WHEN namespace LIKE 'files:%' THEN SUBSTR(namespace, 7)
        ELSE namespace
    END,
    path,
    COALESCE(CAST(NULLIF(value::jsonb ->> 'positionMs', '') AS BIGINT), 0),
    COALESCE(CAST(NULLIF(value::jsonb ->> 'durationMs', '') AS BIGINT), 0),
    COALESCE(CAST(NULLIF(value::jsonb ->> 'watched', '') AS BOOLEAN), FALSE),
    updated_at
FROM vfs_metadata
WHERE key LIKE 'playback.%'
  AND SUBSTR(key, 10) ~ '^[0-9]+$'
  AND LEFT(LTRIM(value), 1) = '{'
ON CONFLICT (user_id, device_serial, rel_path) DO NOTHING;

DROP TABLE IF EXISTS vfs_metadata;

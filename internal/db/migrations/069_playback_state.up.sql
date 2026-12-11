-- Move video playback state out of vfs_metadata into its own table, then drop
-- vfs_metadata (#4602).
CREATE TABLE playback_state (
    user_id       INTEGER NOT NULL,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    position_ms   INTEGER NOT NULL DEFAULT 0,
    duration_ms   INTEGER NOT NULL DEFAULT 0,
    watched       BOOLEAN NOT NULL DEFAULT 0,
    updated_at    DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    PRIMARY KEY (user_id, device_serial, rel_path)
);

INSERT OR IGNORE INTO playback_state (user_id, device_serial, rel_path, position_ms, duration_ms, watched, updated_at)
SELECT
    CAST(SUBSTR(key, 10) AS INTEGER),
    CASE
        WHEN namespace = 'files' THEN ''
        WHEN namespace LIKE 'files:%' THEN SUBSTR(namespace, 7)
        ELSE namespace
    END,
    path,
    COALESCE(CAST(json_extract(value, '$.positionMs') AS INTEGER), 0),
    COALESCE(CAST(json_extract(value, '$.durationMs') AS INTEGER), 0),
    CASE WHEN json_extract(value, '$.watched') IN (1, 'true', '1') THEN 1 ELSE 0 END,
    updated_at
FROM vfs_metadata
WHERE key LIKE 'playback.%'
  AND LENGTH(key) > 9
  AND SUBSTR(key, 10) NOT GLOB '*[^0-9]*'
  AND json_valid(value);

DROP INDEX IF EXISTS idx_vfs_metadata_ns_key;
DROP INDEX IF EXISTS idx_vfs_metadata_ns_path;
DROP TABLE IF EXISTS vfs_metadata;

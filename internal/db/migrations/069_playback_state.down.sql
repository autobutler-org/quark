CREATE TABLE IF NOT EXISTS vfs_metadata (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    namespace   TEXT NOT NULL,
    path        TEXT NOT NULL,
    key         TEXT NOT NULL,
    value       TEXT NOT NULL,
    updated_at  DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    UNIQUE (namespace, path, key)
);

CREATE INDEX IF NOT EXISTS idx_vfs_metadata_ns_path
    ON vfs_metadata (namespace, path);

CREATE INDEX IF NOT EXISTS idx_vfs_metadata_ns_key
    ON vfs_metadata (namespace, key);

DROP TABLE IF EXISTS playback_state;

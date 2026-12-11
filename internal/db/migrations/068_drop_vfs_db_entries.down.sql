CREATE TABLE IF NOT EXISTS vfs_db_entries (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    namespace   TEXT NOT NULL,
    path        TEXT NOT NULL,
    is_dir      BOOLEAN NOT NULL DEFAULT 0,
    size        INTEGER NOT NULL DEFAULT 0,
    mime_type   TEXT NOT NULL DEFAULT '',
    content     BLOB,
    created_at  DATETIME NOT NULL DEFAULT (datetime('now')),
    updated_at  DATETIME NOT NULL DEFAULT (datetime('now')),
    UNIQUE (namespace, path)
);

CREATE INDEX IF NOT EXISTS idx_vfs_db_entries_ns_path
    ON vfs_db_entries (namespace, path);

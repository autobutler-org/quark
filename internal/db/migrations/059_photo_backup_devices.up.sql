-- Photos backup confidence (#3569): which of an account's phones and
-- computers have copied photos to the Quark, and what each last said about
-- its own photo library. client_id is an id the app makes up and keeps on the
-- device. The library columns are NULL for a device that cannot read its
-- library, and last_upload_at until it copies its first photo.
CREATE TABLE photo_backup_devices (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id            INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    client_id          TEXT NOT NULL,
    platform           TEXT NOT NULL,
    library_count      INTEGER,
    library_newest_at  DATETIME,
    library_checked_at DATETIME,
    last_upload_at     DATETIME,
    created_at         DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    UNIQUE (user_id, client_id)
);

-- One row per photo a device copied that is still where it landed: a delete
-- drops the row and a move carries it, as for a favorite. A count of these
-- is a count of photos on the Quark, not of uploads once made.
CREATE TABLE photo_backup_uploads (
    id               INTEGER PRIMARY KEY AUTOINCREMENT,
    backup_device_id INTEGER NOT NULL REFERENCES photo_backup_devices (id) ON DELETE CASCADE,
    device_serial    TEXT NOT NULL DEFAULT '',
    rel_path         TEXT NOT NULL,
    UNIQUE (backup_device_id, device_serial, rel_path)
);

CREATE INDEX idx_photo_backup_uploads_path ON photo_backup_uploads (device_serial, rel_path);

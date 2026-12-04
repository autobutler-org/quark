-- Each account's archive and private collection (#3499). A row hides one
-- photo from the account that wrote it and from nobody else: the photo, its
-- album items and every other account's view are untouched. state is
-- 'archived' or 'private', and a photo can carry both, one row each, so
-- removing one restores exactly what the other left. Removing a mark deletes
-- its row.
CREATE TABLE photo_visibility (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('archived', 'private')),
    created_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    UNIQUE (user_id, device_serial, rel_path, state)
);

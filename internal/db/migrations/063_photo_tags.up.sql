-- Photo tags (#3567): words an account types onto photos, to filter by later.
-- Nothing is read from the image and the file is never touched; a tag is a
-- row beside the photo, like a favorite.
--
-- A tag belongs to the account that made it and goes when the account does.
-- name is shown as typed; name_key is its folded spelling, computed in Go, so
-- "Garden" and "garden" are one tag on both engines.
CREATE TABLE photo_tags (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    name_key TEXT NOT NULL,
    created_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    UNIQUE (user_id, name_key)
);

-- One tag on one photo: a pointer, like an album item. The owner sits on the
-- tag, so an item belongs to whoever owns its tag.
CREATE TABLE photo_tag_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    tag_id INTEGER NOT NULL REFERENCES photo_tags (id) ON DELETE CASCADE,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path TEXT NOT NULL,
    added_at DATETIME NOT NULL DEFAULT (strftime('%Y-%m-%d %H:%M:%f', 'now')),
    UNIQUE (tag_id, device_serial, rel_path)
);

-- Moves, deletes and "the tags on this photo" look a path up across tags.
CREATE INDEX idx_photo_tag_items_path ON photo_tag_items (device_serial, rel_path);

-- Book annotations (#4868): each account's bookmarks and highlights in each
-- book, a note optionally on either. Per account, and the book may be on a
-- read-only or shared drive, so they live here like reading_state rather
-- than beside the book. internal/reading owns the rows; they follow a moved
-- file, go with a deleted one, and go with a deleted account.
--
-- id is a UUID the client makes, so a mark created with no connection keeps
-- its id once it syncs. start_locator and end_locator are opaque to the
-- server, each reader's own spelling of a place; a bookmark has no end.
-- progress is where the mark starts, 0 to 1, the reader's own estimate:
-- locators do not sort, so it is what orders a book's marks. excerpt is the
-- marked text, kept so a highlight can be re-anchored in a corrected edition
-- and listed without opening the book. color is one of the reader's four
-- highlight colors. Lengths and the per-book count are bounded in
-- internal/reading.
CREATE TABLE book_annotations (
    id            TEXT PRIMARY KEY,
    user_id       BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    kind          TEXT NOT NULL CHECK (kind IN ('bookmark', 'highlight')),
    start_locator TEXT NOT NULL,
    end_locator   TEXT NOT NULL DEFAULT '',
    progress      DOUBLE PRECISION NOT NULL DEFAULT 0,
    excerpt       TEXT NOT NULL DEFAULT '',
    note          TEXT NOT NULL DEFAULT '',
    color         TEXT NOT NULL DEFAULT 'yellow',
    created_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- A book's marks for one account, in reading order; also what the per-book
-- count reads.
CREATE INDEX idx_book_annotations_book ON book_annotations (user_id, device_serial, rel_path, progress);

-- A move or delete matches every account's rows by path.
CREATE INDEX idx_book_annotations_path ON book_annotations (device_serial, rel_path);

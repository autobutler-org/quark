-- A cover someone chose for a book (#5229): a JPEG the Quark encoded, and its
-- version, which names the picture in a thumbnail's address. NULL in both is
-- a book that keeps its own cover.
ALTER TABLE book_edits ADD COLUMN cover BYTEA;
ALTER TABLE book_edits ADD COLUMN cover_version TEXT;

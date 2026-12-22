-- Corrections to what a book says about itself, kept beside the library so the
-- book file is never changed (#5228). One row per corrected book, for every
-- account. NULL in a column is a field nobody corrected: the book's own value
-- stands. series '' is "in no series" and series_index 0 "no number". A book
-- in the trash keeps its row under its path there, .trash/<trash name>.
CREATE TABLE book_edits (
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    title         TEXT,
    authors       TEXT,
    series        TEXT,
    series_index  DOUBLE PRECISION,
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by    BIGINT REFERENCES users (id) ON DELETE SET NULL,
    PRIMARY KEY (device_serial, rel_path)
);

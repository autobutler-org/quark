-- The SHA-256 of the copy an upload session replaces (#5576), or '' for a
-- session that names none. Such a session stores overwrite as FALSE: a release
-- that does not know this column then refuses the taken name instead of
-- replacing the file without keeping its old content.
ALTER TABLE upload_sessions
    ADD COLUMN base_sha256 TEXT NOT NULL DEFAULT '';

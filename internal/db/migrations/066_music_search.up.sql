-- Music search on PostgreSQL (#4606). SQLite's is the FTS5 table
-- music_tracks_fts from 036_music_library (unicode61 remove_diacritics 2,
-- no stemmer). This is its counterpart: a text search configuration that
-- folds accents via unaccent without stemming names, and an expression GIN
-- index over title, artist, album_artist, album and genre.
--
-- An expression index rather than a generated column keeps music_tracks'
-- columns identical to SQLite so shared SELECT * / RETURNING * /
-- sqlc.embed(music_tracks) queries produce identical structs on both engines.
--
-- unaccent is installed into public under a transaction advisory lock so
-- parallel test schemas share one extension and dropping a test schema
-- never drops it.
DO $$
DECLARE
    unaccent_schema TEXT;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('quark_ext_unaccent'));
    CREATE EXTENSION IF NOT EXISTS unaccent SCHEMA public;
    SELECT n.nspname INTO unaccent_schema
    FROM pg_extension e
    JOIN pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'unaccent';
    EXECUTE 'CREATE TEXT SEARCH CONFIGURATION music_search (COPY = pg_catalog.simple)';
    EXECUTE format(
        'ALTER TEXT SEARCH CONFIGURATION music_search ALTER MAPPING FOR hword, hword_part, word WITH %I.unaccent, pg_catalog.simple',
        unaccent_schema
    );
END
$$;

CREATE INDEX idx_music_tracks_search_vector ON music_tracks USING GIN ((
    setweight(to_tsvector('music_search'::regconfig, title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, genre), 'D')
));

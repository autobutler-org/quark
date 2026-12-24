-- Smart playlists foundation (#3001):
-- 1. Track added_at timestamp (backfilled from mtime, preserved across re-scans)
--    plus B-tree indexes for year, added_at, duration_ms, and path-prefix
--    pushdown so smart playlists stay fast on a 100,000-track library.
-- 2. Partial indexes on the existing music_ratings and music_favorites tables
--    (120_opensubsonic_favorites_ratings) scoped to item_kind = 'track' so
--    rating and loved rules share one source of truth with OpenSubsonic.
-- 3. Immutable unaccent wrapper music_norm_text and a pg_trgm GIN index for
--    diacritic-folded substring matching in smart playlist text rules.

ALTER TABLE music_tracks
    ADD COLUMN added_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP;

UPDATE music_tracks
SET added_at = to_timestamp(mtime)
WHERE mtime > 0;

CREATE INDEX idx_music_tracks_year
    ON music_tracks (year);

CREATE INDEX idx_music_tracks_added_at
    ON music_tracks (added_at DESC, id DESC);

CREATE INDEX idx_music_tracks_duration
    ON music_tracks (duration_ms);

CREATE INDEX idx_music_tracks_serial_path_prefix
    ON music_tracks (serial, rel_path text_pattern_ops);

CREATE INDEX idx_music_ratings_track_user_rating
    ON music_ratings (user_id, rating DESC, serial, item_key)
    WHERE item_kind = 'track';

CREATE INDEX idx_music_favorites_track_user
    ON music_favorites (user_id, serial, item_key)
    WHERE item_kind = 'track';

DO $$
DECLARE
    unaccent_schema TEXT;
    trgm_schema TEXT;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('quark_ext_unaccent'));
    CREATE EXTENSION IF NOT EXISTS unaccent SCHEMA public;
    SELECT n.nspname INTO unaccent_schema
    FROM pg_extension e
    JOIN pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'unaccent';

    PERFORM pg_advisory_xact_lock(hashtext('quark_ext_pg_trgm'));
    CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA public;
    SELECT n.nspname INTO trgm_schema
    FROM pg_extension e
    JOIN pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'pg_trgm';

    EXECUTE format(
        $fn$
        CREATE OR REPLACE FUNCTION music_norm_text(input TEXT)
        RETURNS TEXT
        LANGUAGE SQL
        IMMUTABLE
        PARALLEL SAFE
        AS $body$
            SELECT %1$I.unaccent('%1$I.unaccent'::regdictionary, lower(COALESCE(input, '')));
        $body$;
        $fn$,
        unaccent_schema
    );

    EXECUTE format(
        'CREATE INDEX idx_music_tracks_search_trgm ON music_tracks USING GIN (music_norm_text(title || '' '' || artist || '' '' || album_artist || '' '' || album || '' '' || genre || '' '' || composer || '' '' || work_title) %I.gin_trgm_ops)',
        trgm_schema
    );
END
$$;

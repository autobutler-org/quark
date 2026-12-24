DROP INDEX IF EXISTS idx_music_tracks_search_vector;

CREATE INDEX idx_music_tracks_search_vector ON music_tracks USING GIN ((
    setweight(to_tsvector('music_search'::regconfig, title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, genre), 'D')
));

DROP TABLE IF EXISTS music_track_credits;

DROP INDEX IF EXISTS idx_music_tracks_grouping;
DROP INDEX IF EXISTS idx_music_tracks_mb_work;
DROP INDEX IF EXISTS idx_music_tracks_recording;
DROP INDEX IF EXISTS idx_music_tracks_work;

ALTER TABLE music_tracks
    DROP COLUMN IF EXISTS soloist,
    DROP COLUMN IF EXISTS ensemble,
    DROP COLUMN IF EXISTS conductor,
    DROP COLUMN IF EXISTS recording_key,
    DROP COLUMN IF EXISTS movement_total,
    DROP COLUMN IF EXISTS movement_no,
    DROP COLUMN IF EXISTS movement_name,
    DROP COLUMN IF EXISTS catalog_no,
    DROP COLUMN IF EXISTS mb_work_id,
    DROP COLUMN IF EXISTS grouping,
    DROP COLUMN IF EXISTS work_source,
    DROP COLUMN IF EXISTS work_key,
    DROP COLUMN IF EXISTS work_title,
    DROP COLUMN IF EXISTS composer_sort,
    DROP COLUMN IF EXISTS composer;

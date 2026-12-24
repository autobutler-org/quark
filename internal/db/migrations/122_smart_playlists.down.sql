DROP INDEX IF EXISTS idx_music_tracks_search_trgm;
DROP FUNCTION IF EXISTS music_norm_text(TEXT);
DROP INDEX IF EXISTS idx_music_favorites_track_user;
DROP INDEX IF EXISTS idx_music_ratings_track_user_rating;
DROP INDEX IF EXISTS idx_music_tracks_serial_path_prefix;
DROP INDEX IF EXISTS idx_music_tracks_duration;
DROP INDEX IF EXISTS idx_music_tracks_added_at;
DROP INDEX IF EXISTS idx_music_tracks_year;

ALTER TABLE music_tracks
    DROP COLUMN IF EXISTS added_at;

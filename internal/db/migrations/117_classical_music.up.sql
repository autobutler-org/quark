-- Classical music metadata columns on music_tracks (#2995).
-- All columns and credits are a derived cache rebuilt from audio file tags on
-- rescan (ScannerVersion 2 -> 3) and default cleanly for non-classical tracks.

ALTER TABLE music_tracks
    ADD COLUMN composer       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN composer_sort  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_title     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_key       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_source    TEXT   NOT NULL DEFAULT '',
    ADD COLUMN grouping       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN mb_work_id     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN catalog_no     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN movement_name  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN movement_no    BIGINT,
    ADD COLUMN movement_total BIGINT,
    ADD COLUMN recording_key  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN conductor      TEXT   NOT NULL DEFAULT '',
    ADD COLUMN ensemble       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN soloist        TEXT   NOT NULL DEFAULT '';

-- Partial B-tree indexes: zero storage and zero write overhead for tracks
-- without classical work tags (pop, rock, jazz, podcasts).
CREATE INDEX idx_music_tracks_work
    ON music_tracks (work_key) WHERE work_key <> '';

CREATE INDEX idx_music_tracks_recording
    ON music_tracks (recording_key) WHERE recording_key <> '';

CREATE INDEX idx_music_tracks_mb_work
    ON music_tracks (mb_work_id) WHERE mb_work_id <> '';

CREATE INDEX idx_music_tracks_grouping
    ON music_tracks (album_key, grouping) WHERE grouping <> '';

-- Normalized per-track person/role credits derived from file tags.
-- Supports multi-value tags (two composers, multiple soloists) and
-- multi-role people (e.g. Leonard Bernstein as composer and conductor).
CREATE TABLE music_track_credits (
    track_id   BIGINT NOT NULL REFERENCES music_tracks (id) ON DELETE CASCADE,
    role       TEXT   NOT NULL,
    name       TEXT   NOT NULL,
    sort_name  TEXT   NOT NULL DEFAULT '',
    instrument TEXT   NOT NULL DEFAULT '',
    position   BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (track_id, role, position)
);

CREATE INDEX idx_music_track_credits_role_name
    ON music_track_credits (role, LOWER(name), track_id);

CREATE INDEX idx_music_track_credits_name
    ON music_track_credits (LOWER(name), role, track_id);

-- Rebuild PostgreSQL full-text search index (from 066_music_search) to cover
-- classical fields alongside existing song/artist/album/genre tags.
DROP INDEX idx_music_tracks_search_vector;

CREATE INDEX idx_music_tracks_search_vector ON music_tracks USING GIN ((
    setweight(to_tsvector('music_search'::regconfig, title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, work_title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, movement_name), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, composer), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, conductor), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, ensemble), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, soloist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, catalog_no), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, genre), 'D')
));

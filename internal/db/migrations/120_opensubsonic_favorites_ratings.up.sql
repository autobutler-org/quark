-- Per-account music favorites (stars) and 1-5 ratings for OpenSubsonic
-- star/unstar/getStarred2, setRating, and getAlbumList2?type=starred|highest
-- (#3003). Kept separate from music_tracks, which is a derived cache rebuilt on
-- rescan (matching 081_music_play_history).
CREATE TABLE music_favorites (
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    item_kind  TEXT NOT NULL CHECK (item_kind IN ('track', 'album', 'artist')),
    serial     TEXT NOT NULL DEFAULT '',
    item_key   TEXT NOT NULL,
    starred_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (item_kind = 'track' OR serial = ''),
    PRIMARY KEY (user_id, item_kind, serial, item_key)
);

CREATE INDEX idx_music_favorites_user_starred
    ON music_favorites (user_id, item_kind, starred_at DESC, serial, item_key);

CREATE TABLE music_ratings (
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    item_kind  TEXT NOT NULL CHECK (item_kind IN ('track', 'album', 'artist')),
    serial     TEXT NOT NULL DEFAULT '',
    item_key   TEXT NOT NULL,
    rating     BIGINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (item_kind = 'track' OR serial = ''),
    PRIMARY KEY (user_id, item_kind, serial, item_key)
);

CREATE INDEX idx_music_ratings_user_rating
    ON music_ratings (user_id, item_kind, rating DESC, updated_at DESC, serial, item_key);

-- Per-user music play history (#3284). Kept separate from music_tracks, which
-- is a derived cache rebuilt on rescan. Follows playback_state (069) after
-- vfs_metadata was dropped (#4602).
CREATE TABLE music_play_history (
    user_id        BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    serial         TEXT NOT NULL DEFAULT '',
    rel_path       TEXT NOT NULL,
    play_count     BIGINT NOT NULL DEFAULT 1,
    last_played_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id, serial, rel_path)
);

CREATE INDEX idx_music_play_history_recent
    ON music_play_history (user_id, last_played_at DESC, serial, rel_path);

CREATE INDEX idx_music_play_history_most
    ON music_play_history (user_id, play_count DESC, last_played_at DESC, serial, rel_path);

-- Smart playlist supporting queries (#3001): move-path propagation for
-- per-user listening state (play history, ratings, favorites) so renaming a
-- track or album folder preserves play counts, last played dates, ratings, and
-- favorites, plus single-track user state lookup for PUT /music/tracks/rating.
--
-- Dynamic smart playlist rule evaluation lives in internal/db/smart_playlist.go
-- (the documented dynamic-query exception alongside internal/db/music_search.go).

-- name: DeleteMusicPlayHistoryUnder :exec
DELETE FROM music_play_history
WHERE
    serial = sqlc.arg(serial)
    AND (
        rel_path = CAST(sqlc.arg(rel_path) AS TEXT)
        OR substr(rel_path, 1, length(CAST(sqlc.arg(rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(rel_path) AS TEXT) || '/'
    );

-- name: MoveMusicPlayHistory :exec
UPDATE music_play_history
SET
    rel_path = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(music_play_history.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    music_play_history.serial = sqlc.arg(serial)
    AND (
        music_play_history.rel_path = CAST(sqlc.arg(old_rel_path) AS TEXT)
        OR substr(music_play_history.rel_path, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
    );

-- name: DeleteMusicTrackRatingsUnder :exec
DELETE FROM music_ratings
WHERE
    item_kind = 'track'
    AND serial = sqlc.arg(serial)
    AND (
        item_key = CAST(sqlc.arg(rel_path) AS TEXT)
        OR substr(item_key, 1, length(CAST(sqlc.arg(rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(rel_path) AS TEXT) || '/'
    );

-- name: MoveMusicTrackRatings :exec
UPDATE music_ratings
SET
    item_key = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(music_ratings.item_key, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    music_ratings.item_kind = 'track'
    AND music_ratings.serial = sqlc.arg(serial)
    AND (
        music_ratings.item_key = CAST(sqlc.arg(old_rel_path) AS TEXT)
        OR substr(music_ratings.item_key, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
    );

-- name: DeleteMusicTrackFavoritesUnder :exec
DELETE FROM music_favorites
WHERE
    item_kind = 'track'
    AND serial = sqlc.arg(serial)
    AND (
        item_key = CAST(sqlc.arg(rel_path) AS TEXT)
        OR substr(item_key, 1, length(CAST(sqlc.arg(rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(rel_path) AS TEXT) || '/'
    );

-- name: MoveMusicTrackFavorites :exec
UPDATE music_favorites
SET
    item_key = CAST(sqlc.arg(new_rel_path) AS TEXT) || substr(music_favorites.item_key, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    music_favorites.item_kind = 'track'
    AND music_favorites.serial = sqlc.arg(serial)
    AND (
        music_favorites.item_key = CAST(sqlc.arg(old_rel_path) AS TEXT)
        OR substr(music_favorites.item_key, 1, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1) = CAST(sqlc.arg(old_rel_path) AS TEXT) || '/'
    );

-- name: GetMusicTrackUserState :one
SELECT
    CAST(COALESCE(r.rating, 0) AS BIGINT) AS rating,
    CAST(f.starred_at IS NOT NULL AS BOOLEAN) AS loved,
    CAST(COALESCE(h.play_count, 0) AS BIGINT) AS play_count,
    h.last_played_at
FROM (SELECT 1) AS anchor
LEFT JOIN music_ratings AS r
    ON r.user_id = sqlc.arg(user_id)
    AND r.item_kind = 'track'
    AND r.serial = sqlc.arg(serial)
    AND r.item_key = sqlc.arg(rel_path)
LEFT JOIN music_favorites AS f
    ON f.user_id = sqlc.arg(user_id)
    AND f.item_kind = 'track'
    AND f.serial = sqlc.arg(serial)
    AND f.item_key = sqlc.arg(rel_path)
LEFT JOIN music_play_history AS h
    ON h.user_id = sqlc.arg(user_id)
    AND h.serial = sqlc.arg(serial)
    AND h.rel_path = sqlc.arg(rel_path);

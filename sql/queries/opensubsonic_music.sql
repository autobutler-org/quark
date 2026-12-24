-- Per-account music favorites (stars) and 1-5 ratings backing OpenSubsonic
-- star, unstar, getStarred2, setRating, and getAlbumList2 starred/highest (#3003).

-- name: StarMusicItem :exec
INSERT INTO music_favorites (user_id, item_kind, serial, item_key, starred_at)
VALUES (
    sqlc.arg(user_id),
    sqlc.arg(item_kind),
    sqlc.arg(serial),
    sqlc.arg(item_key),
    sqlc.arg(starred_at)
)
ON CONFLICT (user_id, item_kind, serial, item_key) DO NOTHING;

-- name: UnstarMusicItem :exec
DELETE FROM music_favorites
WHERE user_id = sqlc.arg(user_id)
  AND item_kind = sqlc.arg(item_kind)
  AND serial = sqlc.arg(serial)
  AND item_key = sqlc.arg(item_key);

-- name: ListMusicFavoritesByUser :many
SELECT item_kind, serial, item_key, starred_at
FROM music_favorites
WHERE user_id = sqlc.arg(user_id)
ORDER BY starred_at DESC, item_kind, serial, item_key;

-- name: UpsertMusicRating :exec
INSERT INTO music_ratings (user_id, item_kind, serial, item_key, rating, updated_at)
VALUES (
    sqlc.arg(user_id),
    sqlc.arg(item_kind),
    sqlc.arg(serial),
    sqlc.arg(item_key),
    sqlc.arg(rating),
    sqlc.arg(updated_at)
)
ON CONFLICT (user_id, item_kind, serial, item_key) DO UPDATE SET
    rating = excluded.rating,
    updated_at = excluded.updated_at;

-- name: DeleteMusicRating :exec
DELETE FROM music_ratings
WHERE user_id = sqlc.arg(user_id)
  AND item_kind = sqlc.arg(item_kind)
  AND serial = sqlc.arg(serial)
  AND item_key = sqlc.arg(item_key);

-- name: ListMusicRatingsByUser :many
SELECT item_kind, serial, item_key, rating, updated_at
FROM music_ratings
WHERE user_id = sqlc.arg(user_id)
ORDER BY rating DESC, updated_at DESC, item_kind, serial, item_key;

-- Classical music credits, work grouping, and browse queries (#2995).
-- Admin requests run the SQL aggregates below directly; non-admin requests
-- stream readable tracks in Go and batch-load credits via
-- ListMusicTrackCreditsByTrackIDs so private folders never leak counts or names.

-- name: DeleteMusicTrackCredits :exec
DELETE FROM music_track_credits
WHERE track_id = sqlc.arg(track_id);

-- name: InsertMusicTrackCredit :exec
INSERT INTO music_track_credits (
    track_id, role, name, sort_name, instrument, position
) VALUES (
    sqlc.arg(track_id), sqlc.arg(role), sqlc.arg(name),
    sqlc.arg(sort_name), sqlc.arg(instrument), sqlc.arg(position)
);

-- name: ListMusicTrackCreditsByTrackIDs :many
SELECT track_id, role, name, sort_name, instrument, position
FROM music_track_credits
WHERE track_id IN (
    SELECT CAST(val AS BIGINT)
    FROM jsonb_array_elements_text(CAST(CAST(sqlc.arg(track_ids) AS TEXT) AS JSONB)) AS val
)
ORDER BY track_id, role, position;

-- name: ListAlbumGroupingTracks :many
SELECT
    id, serial, rel_path, album_artist, album, disc_no,
    composer, grouping, work_source, movement_name, movement_no,
    conductor, ensemble, soloist, mb_work_id, catalog_no, title
FROM music_tracks
WHERE
    album_key = sqlc.arg(album_key)
    AND grouping <> ''
    AND work_source <> 'work'
ORDER BY id;

-- name: UpdateMusicTrackWorkGrouping :exec
UPDATE music_tracks
SET
    work_title    = sqlc.arg(work_title),
    work_key      = sqlc.arg(work_key),
    work_source   = sqlc.arg(work_source),
    recording_key = sqlc.arg(recording_key),
    catalog_no    = sqlc.arg(catalog_no)
WHERE id = sqlc.arg(id);

-- name: SetMusicTrackKeys :exec
UPDATE music_tracks
SET
    album_key     = sqlc.arg(album_key),
    recording_key = sqlc.arg(recording_key)
WHERE id = sqlc.arg(id);

-- name: HasClassicalMusic :one
SELECT EXISTS (
    SELECT 1 FROM music_tracks WHERE work_key <> ''
    UNION ALL
    SELECT 1 FROM music_track_credits WHERE role = 'composer'
) AS has_classical;

-- name: ListMusicComposers :many
SELECT
    CAST(display_row.name AS TEXT) AS name,
    CAST(COALESCE((
        SELECT c2.sort_name
        FROM music_track_credits AS c2
        WHERE
            c2.role = 'composer'
            AND LOWER(c2.name) = grouped.composer_key
            AND c2.sort_name <> ''
        ORDER BY c2.track_id, c2.position
        LIMIT 1
    ), '') AS TEXT) AS sort_name,
    grouped.work_count,
    grouped.recording_count,
    grouped.track_count,
    CAST(COALESCE((
        SELECT t.serial
        FROM music_track_credits AS c2
        JOIN music_tracks AS t ON t.id = c2.track_id
        WHERE c2.role = 'composer' AND LOWER(c2.name) = grouped.composer_key
        ORDER BY CASE WHEN t.cover_source != '' THEN 0 ELSE 1 END, t.rel_path, t.serial
        LIMIT 1
    ), '') AS TEXT) AS cover_serial,
    CAST(COALESCE((
        SELECT t.rel_path
        FROM music_track_credits AS c2
        JOIN music_tracks AS t ON t.id = c2.track_id
        WHERE c2.role = 'composer' AND LOWER(c2.name) = grouped.composer_key
        ORDER BY CASE WHEN t.cover_source != '' THEN 0 ELSE 1 END, t.rel_path, t.serial
        LIMIT 1
    ), '') AS TEXT) AS cover_path
FROM (
    SELECT
        LOWER(c.name) AS composer_key,
        MIN(c.track_id) AS first_track_id,
        CAST(COUNT(DISTINCT NULLIF(t.work_key, '')) AS BIGINT) AS work_count,
        CAST(COUNT(DISTINCT NULLIF(t.recording_key, '')) AS BIGINT) AS recording_count,
        CAST(COUNT(DISTINCT c.track_id) AS BIGINT) AS track_count
    FROM music_track_credits AS c
    JOIN music_tracks AS t ON t.id = c.track_id
    WHERE c.role = 'composer' AND c.name <> ''
    GROUP BY LOWER(c.name)
) AS grouped
JOIN LATERAL (
    SELECT c3.name
    FROM music_track_credits AS c3
    WHERE
        c3.role = 'composer'
        AND LOWER(c3.name) = grouped.composer_key
        AND c3.track_id = grouped.first_track_id
    ORDER BY c3.position
    LIMIT 1
) AS display_row ON TRUE
ORDER BY
    LOWER(COALESCE(NULLIF((
        SELECT c2.sort_name
        FROM music_track_credits AS c2
        WHERE
            c2.role = 'composer'
            AND LOWER(c2.name) = grouped.composer_key
            AND c2.sort_name <> ''
        ORDER BY c2.track_id, c2.position
        LIMIT 1
    ), ''), display_row.name)),
    grouped.composer_key;

-- name: ListMusicWorks :many
SELECT
    grouped.work_key,
    CAST(first_row.work_title AS TEXT) AS title,
    CAST(first_row.composer AS TEXT) AS composer,
    CAST(COALESCE((
        SELECT t.catalog_no
        FROM music_tracks AS t
        WHERE t.work_key = grouped.work_key AND t.catalog_no <> ''
        ORDER BY t.id
        LIMIT 1
    ), '') AS TEXT) AS catalog_no,
    grouped.recording_count,
    grouped.track_count,
    CAST(COALESCE((
        SELECT t.serial
        FROM music_tracks AS t
        WHERE t.work_key = grouped.work_key
        ORDER BY CASE WHEN t.cover_source != '' THEN 0 ELSE 1 END, t.rel_path, t.serial
        LIMIT 1
    ), '') AS TEXT) AS cover_serial,
    CAST(COALESCE((
        SELECT t.rel_path
        FROM music_tracks AS t
        WHERE t.work_key = grouped.work_key
        ORDER BY CASE WHEN t.cover_source != '' THEN 0 ELSE 1 END, t.rel_path, t.serial
        LIMIT 1
    ), '') AS TEXT) AS cover_path
FROM (
    SELECT
        t.work_key,
        MIN(t.id) AS first_id,
        CAST(COUNT(DISTINCT NULLIF(t.recording_key, '')) AS BIGINT) AS recording_count,
        CAST(COUNT(*) AS BIGINT) AS track_count
    FROM music_tracks AS t
    WHERE
        t.work_key <> ''
        AND (
            CAST(sqlc.arg(filter_composer) AS BIGINT) = 0
            OR EXISTS (
                SELECT 1
                FROM music_track_credits AS c
                WHERE
                    c.track_id = t.id
                    AND c.role = 'composer'
                    AND LOWER(c.name) = LOWER(CAST(sqlc.arg(composer) AS TEXT))
            )
        )
    GROUP BY t.work_key
) AS grouped
JOIN music_tracks AS first_row ON first_row.id = grouped.first_id
ORDER BY LOWER(first_row.composer), LOWER(first_row.work_title), grouped.work_key;

-- name: ListMusicTracksByWorkKey :many
SELECT *
FROM music_tracks
WHERE work_key = sqlc.arg(work_key)
ORDER BY
    recording_key,
    COALESCE(disc_no, 0),
    COALESCE(movement_no, 0),
    COALESCE(track_no, 0),
    LOWER(rel_path),
    id;

-- name: ListMusicPersonTrackCredits :many
SELECT
    sqlc.embed(music_tracks),
    c.role,
    c.name AS credit_name,
    c.instrument
FROM music_track_credits AS c
JOIN music_tracks ON music_tracks.id = c.track_id
WHERE LOWER(c.name) = LOWER(sqlc.arg(name))
ORDER BY music_tracks.id, c.role, c.position;

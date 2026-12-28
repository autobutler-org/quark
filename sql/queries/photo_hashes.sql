-- UpsertPhotoHash stores a photo's or video's hashes, and its capture date and
-- GPS position when taken_checked says the EXIF was read. NULL dhash or
-- content_hash keeps the value already stored; a non-NULL value replaces it.
-- A write that did not read EXIF keeps the date and position already stored.
-- motion_video_bytes is kept the same way: NULL says the file was not looked
-- at for an embedded video (#3502). So is projection: NULL says it was not
-- read for one (#4505), and media_kinds: NULL says the file was not read for
-- its kinds (#4178), and embedded_caption: NULL says the file's caption was
-- not read (#4176). width and height are kept the same way, written in the
-- same read (#4540). A pinned capture date (#4446) outlasts every reread of
-- the EXIF.
-- name: UpsertPhotoHash :exec
INSERT INTO photo_hashes (device_serial, rel_path, dhash, content_hash, taken_at, latitude, longitude, taken_checked, motion_video_bytes, projection, media_kinds, embedded_caption, width, height, file_size, file_mtime, original_content_hash)
VALUES (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(dhash), sqlc.arg(content_hash), sqlc.arg(taken_at), sqlc.arg(latitude), sqlc.arg(longitude), sqlc.arg(taken_checked), sqlc.arg(motion_video_bytes), sqlc.arg(projection), sqlc.arg(media_kinds), sqlc.arg(embedded_caption), sqlc.arg(width), sqlc.arg(height), sqlc.arg(file_size), sqlc.arg(file_mtime), sqlc.arg(original_content_hash))
ON CONFLICT (device_serial, rel_path)
DO UPDATE SET
    dhash         = COALESCE(excluded.dhash, photo_hashes.dhash),
    content_hash  = COALESCE(excluded.content_hash, photo_hashes.content_hash),
    taken_at      = CASE WHEN excluded.taken_checked AND NOT photo_hashes.taken_pinned THEN excluded.taken_at ELSE photo_hashes.taken_at END,
    latitude      = CASE WHEN excluded.taken_checked THEN excluded.latitude ELSE photo_hashes.latitude END,
    longitude     = CASE WHEN excluded.taken_checked THEN excluded.longitude ELSE photo_hashes.longitude END,
    taken_checked = photo_hashes.taken_checked OR excluded.taken_checked,
    motion_video_bytes = COALESCE(excluded.motion_video_bytes, photo_hashes.motion_video_bytes),
    projection    = COALESCE(excluded.projection, photo_hashes.projection),
    media_kinds   = COALESCE(excluded.media_kinds, photo_hashes.media_kinds),
    embedded_caption = COALESCE(excluded.embedded_caption, photo_hashes.embedded_caption),
    width         = COALESCE(excluded.width, photo_hashes.width),
    height        = COALESCE(excluded.height, photo_hashes.height),
    file_size     = COALESCE(excluded.file_size, photo_hashes.file_size),
    file_mtime    = COALESCE(excluded.file_mtime, photo_hashes.file_mtime),
    original_content_hash = COALESCE(excluded.original_content_hash, photo_hashes.original_content_hash),
    computed_at   = strftime('%Y-%m-%d %H:%M:%f', 'now');

-- SetPhotoTakenAt records the capture date (#2592) and GPS position (#3557)
-- of a photo whose hashes are already stored. A pinned capture date (#4446)
-- is kept.
-- name: SetPhotoTakenAt :exec
UPDATE photo_hashes
SET taken_at = CASE WHEN photo_hashes.taken_pinned THEN photo_hashes.taken_at ELSE sqlc.arg(taken_at) END, latitude = sqlc.arg(latitude), longitude = sqlc.arg(longitude), taken_checked = TRUE
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- PinPhotoTakenAt records a capture date that did not come from the photo's
-- EXIF, such as the one a Google Takeout sidecar carries (#4446), and marks
-- it so an EXIF reread keeps it. A photo with no row gets one holding only
-- the date: the backfill fills in its hashes and position.
-- name: PinPhotoTakenAt :exec
INSERT INTO photo_hashes (device_serial, rel_path, taken_at, taken_pinned)
VALUES (sqlc.arg(device_serial), sqlc.arg(rel_path), sqlc.arg(taken_at), TRUE)
ON CONFLICT (device_serial, rel_path)
DO UPDATE SET taken_at = excluded.taken_at, taken_pinned = TRUE;

-- GetPinnedPhotoTakenAt returns a photo's pinned capture date (#4446), for
-- the detail view to show in place of the EXIF's. No row means none.
-- name: GetPinnedPhotoTakenAt :one
SELECT taken_at
FROM photo_hashes
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path) AND taken_pinned = TRUE;

-- ListPhotoHashStates reports what is stored for every photo, for the
-- backfill to find what is missing.
-- name: ListPhotoHashStates :many
SELECT
    device_serial, rel_path, dhash,
    CAST(content_hash IS NOT NULL AS BOOLEAN) AS has_content_hash,
    taken_checked,
    CAST(motion_video_bytes IS NOT NULL AS BOOLEAN) AS motion_checked,
    CAST(projection IS NOT NULL AS BOOLEAN) AS projection_checked,
    CAST(media_kinds IS NOT NULL AS BOOLEAN) AS kinds_checked,
    CAST(embedded_caption IS NOT NULL AS BOOLEAN) AS caption_checked,
    CAST(width IS NOT NULL AND height IS NOT NULL AS BOOLEAN) AS size_checked
FROM photo_hashes;

-- SetPhotoMotionVideo records the size of the video embedded in a photo whose
-- hashes are already stored, 0 for a photo holding none (#3502).
-- name: SetPhotoMotionVideo :exec
UPDATE photo_hashes
SET motion_video_bytes = sqlc.arg(motion_video_bytes)
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- ListMotionPhotos returns every photo known to hold an embedded video, for
-- the listing to badge.
-- name: ListMotionPhotos :many
SELECT device_serial, rel_path
FROM photo_hashes
WHERE motion_video_bytes > 0;

-- SetPhotoProjection records how a photo whose hashes are already stored is
-- projected, '' for a flat photo (#4505).
-- name: SetPhotoProjection :exec
UPDATE photo_hashes
SET projection = sqlc.arg(projection)
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- SetPhotoEmbeddedCaption records the caption the file of a photo whose
-- hashes are already stored carries, '' for a photo without one (#4176).
-- name: SetPhotoEmbeddedCaption :exec
UPDATE photo_hashes
SET embedded_caption = sqlc.arg(embedded_caption)
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- ListProjectedPhotos returns every photo known to be a panorama or a 360
-- photo, with its kind, for the listing to badge.
-- name: ListProjectedPhotos :many
SELECT device_serial, rel_path, CAST(projection AS TEXT) AS projection
FROM photo_hashes
WHERE projection IS NOT NULL AND projection <> '';

-- SetPhotoMediaKinds records the kinds of media a photo whose row is already
-- stored is, a photoutil.MediaKind bit set (#4178), and its upright width and
-- height (#4540), all read from its headers in one pass.
-- name: SetPhotoMediaKinds :exec
UPDATE photo_hashes
SET media_kinds = sqlc.arg(media_kinds), width = sqlc.arg(width), height = sqlc.arg(height)
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- ListPhotoMediaKinds returns the kinds of every photo and video whose file
-- has been read for them, for the Media types views to filter and count by.
-- name: ListPhotoMediaKinds :many
SELECT device_serial, rel_path, CAST(media_kinds AS BIGINT) AS media_kinds
FROM photo_hashes
WHERE media_kinds IS NOT NULL;

-- ListPhotoSizes returns the upright width and height of every photo and
-- video whose size is known, for the dimensions rule of a collection (#4540).
-- name: ListPhotoSizes :many
SELECT device_serial, rel_path, CAST(width AS BIGINT) AS width, CAST(height AS BIGINT) AS height
FROM photo_hashes
WHERE width > 0 AND height > 0;

-- ListPhotoTakenAt returns every capture date known, for the date-taken sort.
-- name: ListPhotoTakenAt :many
SELECT device_serial, rel_path, taken_at
FROM photo_hashes
WHERE taken_at IS NOT NULL;

-- ListPhotoLocations returns every GPS position known, for the Locations
-- view (#3557). Callers drop the photos the account cannot read.
-- name: ListPhotoLocations :many
SELECT device_serial, rel_path, latitude, longitude, taken_at
FROM photo_hashes
WHERE latitude IS NOT NULL AND longitude IS NOT NULL;

-- name: ListExactDuplicates :many
SELECT content_hash, device_serial, rel_path
FROM photo_hashes
WHERE content_hash IS NOT NULL
  AND content_hash IN (
      SELECT content_hash FROM photo_hashes
      WHERE content_hash IS NOT NULL
      GROUP BY content_hash HAVING COUNT(*) > 1
  )
ORDER BY content_hash, device_serial, rel_path;

-- name: ListNearDuplicates :many
SELECT dhash, content_hash, device_serial, rel_path
FROM photo_hashes
WHERE dhash IS NOT NULL
ORDER BY dhash, device_serial, rel_path;

-- ListPhotosByContentHash returns every place one content hash is stored, for
-- a client asking which photos the Quark already holds (#4161). It takes one
-- hash, not a list.
-- name: ListPhotosByContentHash :many
SELECT device_serial, rel_path
FROM photo_hashes
WHERE content_hash = sqlc.arg(content_hash)
ORDER BY id;

-- ListPhotosByContentHashes returns every stored photo or video matching any
-- of the given SHA-256 content hashes or preserved pre-edit hashes (#3701).
-- Hashes travel as a JSON array in TEXT (db.MarshalStringList) rather than
-- TEXT[] so sqlc's database/sql backend does not import github.com/lib/pq.
-- ANY (ARRAY(...)) rather than IN (SELECT ...) lets PostgreSQL use both hash
-- indexes; with IN, the OR makes it read the whole table (#5805).
-- name: ListPhotosByContentHashes :many
SELECT device_serial, rel_path, content_hash, original_content_hash, file_size, file_mtime
FROM photo_hashes
WHERE
    content_hash = ANY (ARRAY(SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(hashes) AS TEXT) AS JSONB))))
    OR original_content_hash = ANY (ARRAY(SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(hashes) AS TEXT) AS JSONB))))
ORDER BY id;

-- GetPhotoHash returns the stored content hash, preserved pre-edit hash, and
-- file metadata for one photo or video (#3701).
-- name: GetPhotoHash :one
SELECT content_hash, original_content_hash, file_size, file_mtime
FROM photo_hashes
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- SetPhotoEditHash records the edited file's content hash and metadata after a
-- replace edit on the Quark, preserving the first pre-edit hash in
-- original_content_hash so phones never falsely flag edited photos as deleted
-- (#3701). Clears dhash so duplicate detection re-hashes the edited pixels.
-- name: SetPhotoEditHash :exec
INSERT INTO photo_hashes (device_serial, rel_path, content_hash, original_content_hash, file_size, file_mtime, computed_at)
VALUES (
    sqlc.arg(device_serial),
    sqlc.arg(rel_path),
    sqlc.arg(content_hash),
    sqlc.arg(original_content_hash),
    sqlc.arg(file_size),
    sqlc.arg(file_mtime),
    CURRENT_TIMESTAMP
)
ON CONFLICT (device_serial, rel_path)
DO UPDATE SET
    dhash = NULL,
    content_hash = excluded.content_hash,
    original_content_hash = COALESCE(photo_hashes.original_content_hash, excluded.original_content_hash),
    file_size = excluded.file_size,
    file_mtime = excluded.file_mtime,
    computed_at = CURRENT_TIMESTAMP;

-- ClearPhotoOriginalHash restores a reverted photo's content hash and clears
-- original_content_hash once the kept pre-edit original is restored onto disk
-- (#3701). Clears dhash so duplicate detection re-hashes the restored pixels.
-- name: ClearPhotoOriginalHash :exec
INSERT INTO photo_hashes (device_serial, rel_path, content_hash, original_content_hash, file_size, file_mtime, computed_at)
VALUES (
    sqlc.arg(device_serial),
    sqlc.arg(rel_path),
    sqlc.arg(content_hash),
    NULL,
    sqlc.arg(file_size),
    sqlc.arg(file_mtime),
    CURRENT_TIMESTAMP
)
ON CONFLICT (device_serial, rel_path)
DO UPDATE SET
    dhash = NULL,
    content_hash = excluded.content_hash,
    original_content_hash = NULL,
    file_size = excluded.file_size,
    file_mtime = excluded.file_mtime,
    computed_at = CURRENT_TIMESTAMP;

-- MovePhotoHashes re-keys photo_hashes rows when a photo or folder is moved or
-- renamed so backup status stays honest without waiting for a full rescan
-- (#3701).
-- name: MovePhotoHashes :exec
UPDATE photo_hashes
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_hashes.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_hashes.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_hashes.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_hashes.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    );

-- ListContentHashedPhotoPaths returns every indexed photo or video path that
-- carries a content hash, for per-library backup status counts (#3701).
-- Callers filter rows by accessutil.Read.
-- name: ListContentHashedPhotoPaths :many
SELECT device_serial, rel_path
FROM photo_hashes
WHERE content_hash IS NOT NULL
ORDER BY id;

-- DeletePhotoHash drops the hashes of one photo that is no longer on disk.
-- name: DeletePhotoHash :exec
DELETE FROM photo_hashes
WHERE device_serial = sqlc.arg(device_serial) AND rel_path = sqlc.arg(rel_path);

-- DeletePhotoHashesUnder drops the hashes of a deleted or moved path, and of
-- everything under it when the path is a folder.
-- name: DeletePhotoHashesUnder :exec
DELETE FROM photo_hashes
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

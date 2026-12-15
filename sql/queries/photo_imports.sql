-- AddPhotoImport records that a photo reached an account's library by an
-- automatic import (#978). A photo already recorded keeps its first arrival,
-- so reporting it again never moves it back to the top of To-Do.
-- name: AddPhotoImport :exec
INSERT INTO photo_imports (user_id, device_serial, rel_path)
VALUES (sqlc.arg(user_id), sqlc.arg(device_serial), sqlc.arg(rel_path))
ON CONFLICT (user_id, device_serial, rel_path) DO NOTHING;

-- ListPhotoImportsSince is the account's imported photos that arrived at or
-- after since.
-- name: ListPhotoImportsSince :many
SELECT device_serial, rel_path, imported_at
FROM photo_imports
WHERE user_id = sqlc.arg(user_id) AND imported_at >= sqlc.arg(since)
ORDER BY id;

-- HasPhotoImports reports whether any photo reached the account by an
-- automatic import, which is when its To-Do collection is made.
-- name: HasPhotoImports :one
SELECT EXISTS (SELECT 1 FROM photo_imports WHERE user_id = sqlc.arg(user_id));

-- DeletePhotoImportsUnder drops the record of a deleted path, and of
-- everything under it when the path is a folder, for every account.
-- name: DeletePhotoImportsUnder :exec
DELETE FROM photo_imports
WHERE
    device_serial = sqlc.arg(device_serial)
    AND (
        rel_path = sqlc.arg(rel_path)
        OR substr(rel_path, 1, length(sqlc.arg(rel_path)) + 1) = sqlc.arg(rel_path) || '/'
    );

-- MovePhotoImports points the records at a moved file or folder. The count
-- guard skips a row whose destination the account already has, as in
-- MovePhotoBackupUploads; DeletePhotoImportsUnder on the old path clears
-- those leftovers.
-- name: MovePhotoImports :exec
UPDATE photo_imports
SET
    device_serial = sqlc.arg(new_device_serial),
    rel_path = sqlc.arg(new_rel_path) || substr(photo_imports.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
WHERE
    photo_imports.device_serial = sqlc.arg(old_device_serial)
    AND (
        photo_imports.rel_path = sqlc.arg(old_rel_path)
        OR substr(photo_imports.rel_path, 1, length(sqlc.arg(old_rel_path)) + 1) = sqlc.arg(old_rel_path) || '/'
    )
    AND (
        SELECT
            COUNT(*)
        FROM
            photo_imports AS held
        WHERE
            held.user_id = photo_imports.user_id
            AND held.device_serial = sqlc.arg(new_device_serial)
            AND held.rel_path = sqlc.arg(new_rel_path) || substr(photo_imports.rel_path, length(CAST(sqlc.arg(old_rel_path) AS TEXT)) + 1)
    ) = 0;

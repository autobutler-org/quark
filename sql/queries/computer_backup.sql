-- ReportComputerBackup stores what a computer says about its folder backup,
-- replacing its last report (#5579). created_at keeps the first report's time.
-- No row is written, and the count is 0, for a new computer when the account
-- already has max_computers others.
-- name: ReportComputerBackup :execrows
INSERT INTO computer_backups (
    user_id,
    client_id,
    name,
    backup_enabled,
    target_serial,
    files_backed_up,
    files_left,
    files_failed,
    files_deleted_on_quark,
    skipped,
    folders,
    folders_missing,
    folders_unreadable,
    last_finished_at,
    reported_at,
    created_at
)
SELECT
    CAST(sqlc.arg(user_id) AS BIGINT),
    CAST(sqlc.arg(client_id) AS TEXT),
    CAST(sqlc.arg(name) AS TEXT),
    CAST(sqlc.arg(backup_enabled) AS BOOLEAN),
    CAST(sqlc.arg(target_serial) AS TEXT),
    CAST(sqlc.arg(files_backed_up) AS BIGINT),
    CAST(sqlc.arg(files_left) AS BIGINT),
    CAST(sqlc.arg(files_failed) AS BIGINT),
    CAST(sqlc.arg(files_deleted_on_quark) AS BIGINT),
    CAST(sqlc.arg(skipped) AS TEXT),
    CAST(sqlc.arg(folders) AS BIGINT),
    CAST(sqlc.arg(folders_missing) AS BIGINT),
    CAST(sqlc.arg(folders_unreadable) AS BIGINT),
    CAST(sqlc.narg(last_finished_at) AS TIMESTAMPTZ),
    CAST(sqlc.arg(reported_at) AS TIMESTAMPTZ),
    CAST(sqlc.arg(reported_at) AS TIMESTAMPTZ)
WHERE (
    SELECT COUNT(*)
    FROM computer_backups AS other
    WHERE
        other.user_id = CAST(sqlc.arg(user_id) AS BIGINT)
        AND other.client_id <> CAST(sqlc.arg(client_id) AS TEXT)
) < CAST(sqlc.arg(max_computers) AS BIGINT)
ON CONFLICT (user_id, client_id) DO UPDATE SET
    name = excluded.name,
    backup_enabled = excluded.backup_enabled,
    target_serial = excluded.target_serial,
    files_backed_up = excluded.files_backed_up,
    files_left = excluded.files_left,
    files_failed = excluded.files_failed,
    files_deleted_on_quark = excluded.files_deleted_on_quark,
    skipped = excluded.skipped,
    folders = excluded.folders,
    folders_missing = excluded.folders_missing,
    folders_unreadable = excluded.folders_unreadable,
    last_finished_at = excluded.last_finished_at,
    reported_at = excluded.reported_at;

-- name: ListComputerBackups :many
SELECT *
FROM computer_backups
WHERE user_id = sqlc.arg(user_id)
ORDER BY id;

-- name: DeleteComputerBackup :execrows
DELETE FROM computer_backups
WHERE user_id = sqlc.arg(user_id) AND client_id = sqlc.arg(client_id);

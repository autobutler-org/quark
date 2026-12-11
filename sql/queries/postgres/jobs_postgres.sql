-- ListJobs lists every job of the given kinds, newest first. It and
-- ListUserJobs are written once per engine, because an IN-list over a
-- parameter has no form both accept (rule 15 in sql/queries/AGENTS.md). This
-- is the PostgreSQL form and sql/queries/sqlite/jobs_sqlite.sql the SQLite
-- one: change both together.
--
-- Kinds travels as a JSON array in TEXT rather than TEXT[] so sqlc's
-- database/sql backend does not import github.com/lib/pq for pq.Array;
-- postgresQueries encodes []string to JSON before calling pgdb.
-- name: ListJobs :many
SELECT
    *
FROM
    jobs
WHERE
    kind IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB)))
ORDER BY
    id DESC;

-- ListJobs for one account, so a non-admin's listing never loads every other
-- account's jobs (#2756).
-- name: ListUserJobs :many
SELECT
    *
FROM
    jobs
WHERE
    user_id = sqlc.arg(user_id)
    AND kind IN (SELECT jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB)))
ORDER BY
    id DESC;

# `sql/queries/AGENTS.md`

How to write sqlc queries for Quark's PostgreSQL database (#4609). The root [`AGENTS.md`](../../AGENTS.md)
says where SQL lives and how it reaches Go; [`internal/db/AGENTS.md`](../../internal/db/AGENTS.md) covers the
schema side.

`sqlc.yaml` has a single `postgresql` block that compiles `sql/queries/` against `internal/db/migrations/`
and emits Go code directly into `internal/db/` (`package db`, `sql_package: "database/sql"`).

## Verification

- **`make check/lint/sqlc`** runs `sqlc vet` over every query in `sql/queries/`.
- **`TestEveryGeneratedQueryPrepares`** (`internal/db/prepare_test.go`) prepares every generated statement
  against a real migrated PostgreSQL schema.
- **Regenerate and commit.** After any query or migration edit, run `make generate/backend/sqlc` and commit
  the generated files; CI regenerates and fails on a diff.

## Query conventions

- **Named parameters (`sqlc.arg(name)`)** keep generated parameter structs readable and explicit. Quote names
  that collide with reserved keywords (`sqlc.arg('limit')`, `sqlc.arg('offset')`).
- **Explicit ordering:** any `SELECT` whose callers rely on deterministic row order must carry an `ORDER BY`.
- **String-slice `IN` filters:** pass a JSON-encoded array string via `db.MarshalStringList` and expand it
  with `jsonb_array_elements_text(CAST(CAST(sqlc.arg(kinds) AS TEXT) AS JSONB))` so sqlc's `database/sql`
  output does not import `github.com/lib/pq` (`ListJobs` and `ListUserJobs` in `sql/queries/jobs.sql`).
  Between two such filters joined with `OR`, write `= ANY (ARRAY(SELECT ...))` instead of `IN (SELECT ...)`:
  PostgreSQL cannot use an index for the `IN` form there (`ListPhotosByContentHashes`).
- **Job claiming:** `ClaimJob` uses PostgreSQL's `FOR UPDATE SKIP LOCKED` to avoid lock contention and
  double-claiming across concurrent instances.
- **sqlc traps:** sqlc never deletes stale `*.sql.go` files when a `.sql` file is renamed or removed — delete
  obsolete generated files manually.

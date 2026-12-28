# PostgreSQL for local development

Quark's database is PostgreSQL. The server reads its connection URL from `QUARK_DATABASE_URL`
(`db.ConfigFromEnv`) and refuses to start without one. This page is how to run a database locally and point the
server and the tests at it.

## Prerequisites

Docker with the Compose plugin (`docker compose`, v2). Docker Desktop includes it. `make check/docker/compose`
tells you whether yours does. Nothing else: no local PostgreSQL install, no `psql`.

## Running the server

```bash
make serve/postgres   # start PostgreSQL in the background, wait until it accepts connections
make watch/backend    # run the server against it, with hot reload (or make serve/backend)
make serve/frontend   # the Flutter web app, in another terminal
```

`make serve/postgres` returns once the database is healthy, so the next command can follow it directly. It is
safe to run again when the database is already up.

The Makefile exports `QUARK_DATABASE_URL` itself, so the server and the tests find the database with nothing to
set:

| Variable             | Default                                                       |
| -------------------- | ------------------------------------------------------------- |
| `QUARK_DATABASE_URL` | `postgres://quark:quark@127.0.0.1:5432/quark?sslmode=disable` |

The port in it is `POSTGRES_PORT` (see [Image and port](#image-and-port)). Set `QUARK_DATABASE_URL` on the
command line, in your environment or in `.env`, which the Makefile includes, to use another database.

`serve/backend`, `watch/backend`, `serve/docker` and the backend test targets depend on `check/db`. If nothing
is listening on `127.0.0.1:$(POSTGRES_PORT)`, the target stops before it builds anything and prints the fix:
`make serve/postgres`, or start Docker first. `make check/db` runs that check on its own.

`serve/docker` passes `QUARK_DATABASE_URL` with the host `postgres` in place of `127.0.0.1`, because a container
reaches the database over the compose network rather than the host's loopback. Its port is always 5432:
`POSTGRES_PORT` moves the port published on the host, not the one inside that network.

## The database

[`compose.yaml`](../../compose.yaml) runs one PostgreSQL container, for development only:

- user, password and database are all `quark`. The credentials are throwaway on purpose.
- the port is published on `127.0.0.1` only, so nothing else on your network can reach it.
- data lives in the `quark_postgres` Docker volume and survives a restart. The volume is mounted at
  `/var/lib/postgresql` and `PGDATA` is set to `/var/lib/postgresql/pgdata`, a layout every supported image
  accepts.
- `max_locks_per_transaction` is 512, so the lock table has room for `go test` running 16 packages at once
  (#5685). A PostgreSQL you run yourself needs the same setting, or the tests can fail with
  `out of shared memory` on a machine with many CPUs. The workflows' service containers set it too.
- `pg_trgm`, which filename search needs, ships in the image. The migration that adds filename search enables
  it (#2956), so there is no init script here to keep in step with the migrations.

| Target                     | What it does                                              |
| -------------------------- | --------------------------------------------------------- |
| `make serve/postgres`      | start it in the background and wait until it is healthy   |
| `make clean/postgres`      | stop it; the data stays                                   |
| `make clean/postgres/data` | stop it and delete the data                               |

To reset the database, run `make clean/postgres/data` and then `make serve/postgres`. `make clean` stops the
database too, and keeps its data.

### Image and port

Two variables change what runs. Pass them on the `make` command line, export them, or put them in `.env`, which
both the Makefile and `docker compose` read.

| Variable         | Default                         | What it sets                                             |
| ---------------- | ------------------------------- | -------------------------------------------------------- |
| `POSTGRES_IMAGE` | the pin in `compose.yaml`       | the image `compose.yaml` runs                            |
| `POSTGRES_PORT`  | `5432`                          | the host port, for the container, the URL and `check/db` |

```bash
make serve/postgres POSTGRES_IMAGE=postgres:18
make serve/postgres POSTGRES_PORT=55432
make serve/backend POSTGRES_PORT=55432
```

`POSTGRES_PORT` has to reach every target that uses the database, not only `serve/postgres`, which is what
`.env` is for. If port 5432 is already taken by a PostgreSQL of your own, `make serve/postgres` fails to bind
it: set `POSTGRES_PORT` to a free one.

The default image is written once, in `compose.yaml`, so Renovate can move it. A data directory belongs to the
major version that created it, and PostgreSQL will not start on another's: after changing the major, whether
through `POSTGRES_IMAGE` or a Renovate bump, run `make clean/postgres/data` to start empty.

An image at 17 or older also gets an empty anonymous volume at `/var/lib/postgresql/data`, which those images
declare for themselves. Nothing is stored in it, and `make clean/postgres` leaves it behind; `docker volume
prune` clears those.

## Tests

Every backend suite runs on PostgreSQL. `dbtest.NewDB` gives each test a database of its own on the server at
`QUARK_DATABASE_URL`, and drops it when the test ends, so your data is left alone. The databases are copies of
`quark_test_template_<digest>`, which the first test migrates the way the server migrates. There is one for
each set of migrations. Making a new one also drops the test databases that are more than a day old. If your server
keeps its data in memory, set `QUARK_TEST_COPY_STRATEGY=FILE_COPY` as CI does, and it copies them faster.

`make test/unit/backend` and `make test/integration/backend` need the database up; if no database answers they stop
and tell you to run `make serve/postgres`.

```bash
make serve/postgres
make test/db/postgres
```

`make test/db/postgres` is the quick subset for database work: the packages that exercise the database layer
most directly, run with `-count=1` because Go's test cache cannot see the database. Among them:

- **The query and schema layer** (`internal/db/...`). Every statement sqlc generated is prepared
  (`TestEveryGeneratedQueryPrepares`), the migrations run down and up again, the queries are driven through
  `db.Querier`, and the move from a SQLite `quark.db` is tested end to end.
- **Startup** (`internal/db`). An empty database is opened the way the server opens it
  (`db.ConnectToPostgres`): connect, migrate, and refuse a database that is dirty, unsafe or not Quark's,
  without changing it. Several starts at once on one database all come up.
- **Serving** (`internal/server`). `TestPostgresServesFirstRun` starts Quark on an empty schema the way
  `quark serve` does and drives a first run over HTTP: setup, sign-in, accounts, groups and albums, search,
  backup validation, and a factory reset.
- **The packages that lean on the database** (`pkg/util/sqlutil`, `pkg/util/searchutil`, `pkg/backup`,
  `pkg/util/authutil`, `internal/chat`, `internal/music`, `internal/photos`, `internal/vault`).

In CI, `test.yml`'s `test-backend-suite` job runs the full backend suite against a PostgreSQL service container
with the same image and credentials as `compose.yaml`.

[`sql/queries/AGENTS.md`](../../sql/queries/AGENTS.md) has the rules for writing a query, and
[`internal/db/AGENTS.md`](../../internal/db/AGENTS.md) the rules for migrations.

## Connecting with psql

With `psql` installed:

```bash
psql postgres://quark:quark@127.0.0.1:5432/quark
```

Without it, use the one inside the container:

```bash
docker compose exec postgres psql -U quark quark
```

## An old `quark.db`

A data directory from a build that ran on SQLite holds `quark.db`. `quark serve` moves it into an empty
PostgreSQL database when it starts and archives the file; [Moving to PostgreSQL](postgres-move.md) has the
details. To start over instead, delete `quark.db` from the data directory.

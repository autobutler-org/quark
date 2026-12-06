// Package db is Quark's database layer, for both engines it runs on: SQLite, the default, and PostgreSQL
// (#2955). It holds the connection to each, the golang-migrate migrations under migrations/ and
// migrations_postgres/, and the query methods sqlc generates from sql/queries/, for SQLite here and for
// PostgreSQL in pgdb. Code outside this package reaches the database through the Querier interface, which
// NewQueries and InTx hand out for whichever engine the connection is on, and never asks which engine that is.
package db

import (
	"context"
	"database/sql"
	"embed"
	"errors"
	"fmt"
	"log/slog"

	// Registers the "sqlite" database/sql driver used by every connection here.
	_ "modernc.org/sqlite"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/sqlite"
	"github.com/golang-migrate/migrate/v4/source"
	"github.com/golang-migrate/migrate/v4/source/iofs"
)

type DatabaseSqlc struct {
	Db      *sql.DB
	Queries Querier
}

// NewQueries returns the generated queries for the engine sqlDB is connected
// to, bound to its pool. It and InTx are the only places outside the tests
// that build them, so they are where the engine behind Querier gets chosen.
//
// It takes the pool and nothing narrower, because the pool is what says which
// engine this is: queries on a transaction come from InTx.
func NewQueries(sqlDB *sql.DB) Querier {
	return queriesFor(BackendOf(sqlDB), sqlDB)
}

// InTx runs fn against queries bound to one transaction on sqlDB, committing
// only if fn returns nil. An error from fn rolls the transaction back and comes
// back as it is, so callers can still match it with errors.Is; a panic in fn
// rolls back too and keeps unwinding.
func InTx(ctx context.Context, sqlDB *sql.DB, fn func(Querier) error) error {
	backend := BackendOf(sqlDB)
	if backend == Postgres {
		tx, err := sqlDB.BeginTx(ctx, nil)
		if err != nil {
			return fmt.Errorf("begin transaction: %w", err)
		}
		// A no-op once Commit has run.
		defer tx.Rollback()
		if err := fn(queriesFor(backend, tx)); err != nil {
			return err
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("commit transaction: %w", err)
		}
		return nil
	}
	return inImmediateTx(ctx, sqlDB, fn)
}

// inImmediateTx is InTx on SQLite. It issues BEGIN IMMEDIATE by hand, which
// database/sql's BeginTx cannot: a deferred transaction that reads and then
// writes has to upgrade its read lock, and SQLite refuses that at once, without
// waiting out busy_timeout, when another writer is queued behind the read. That
// was POST /vault/items answering 500 SQLITE_BUSY. Taking the write lock first
// makes the other writer wait instead.
func inImmediateTx(ctx context.Context, sqlDB *sql.DB, fn func(Querier) error) error {
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return fmt.Errorf("begin transaction: %w", err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(ctx, `BEGIN IMMEDIATE`); err != nil {
		return fmt.Errorf("begin transaction: %w", err)
	}
	committed := false
	defer func() {
		if !committed {
			// Not ctx: a canceled request must still roll back, and so must a panic.
			_, _ = conn.ExecContext(context.WithoutCancel(ctx), `ROLLBACK`)
		}
	}()
	if err := fn(queriesFor(SQLite, conn)); err != nil {
		return err
	}
	if _, err := conn.ExecContext(ctx, `COMMIT`); err != nil {
		return fmt.Errorf("commit transaction: %w", err)
	}
	committed = true
	return nil
}

func (d *DatabaseSqlc) Exec(query string, args ...any) (sql.Result, error) {
	if d == nil {
		return nil, fmt.Errorf("database not initialized")
	}
	return d.Db.Exec(query, args...)
}

func (d *DatabaseSqlc) Query(query string, args ...any) (*sql.Rows, error) {
	if d == nil {
		return nil, fmt.Errorf("database not initialized")
	}
	return d.Db.Query(query, args...)
}

//go:embed migrations
var migrations embed.FS

// newMigrationSource opens the embedded migration set.
func newMigrationSource() (source.Driver, error) {
	migrationSource, err := iofs.New(migrations, "migrations")
	if err != nil {
		return nil, fmt.Errorf("failed to create iofs source: %w", err)
	}
	return migrationSource, nil
}

// initSchema brings the database up to this build's schema, and never empties
// one to get there (#3127). What it does with a database whose recorded
// version the migrations cannot carry forward depends on which case
// classifyMigrationState found:
//
//   - Stamped under the numbering from before #1758: no build can migrate it,
//     so the file is renamed aside with its rows in it and the migrations run
//     on a fresh one. database then holds the new handle, and the Quark comes
//     up at first-run setup.
//
//   - Dirty, at a version this build has: the migration is replayed in a
//     transaction that is rolled back. A replay that finds the migration
//     already applied clears the flag; a clean replay of a migration that
//     does not write rows moves the stamp back one version so the run below
//     applies it. Either way the accounts stay. Anything else is refused.
//
//   - Newer than this build, or anything unexplained: the data is probably
//     intact, so nothing is touched and the error, which stops the server,
//     carries the repair.
func initSchema(database *DatabaseSqlc) error {
	migrationSource, err := newMigrationSource()
	if err != nil {
		return err
	}

	// Checked before the migrate instance is built, because building one
	// creates schema_migrations and an empty table is indistinguishable from a
	// database that never had one.
	state, err := classifyMigrationState(database.Db, migrationSource)
	if err != nil {
		return err
	}
	if state.Kind == migrationStateDirty && state.Version >= state.First && state.Version <= state.Highest {
		repaired, repairErr := repairDirtySchema(database.Db, migrationSource, state.Version)
		if repairErr != nil && !errors.Is(repairErr, errDirtyLeft) {
			return repairErr
		}
		if !repaired {
			return refuseDirty(database, state, migrationSource, repairErr)
		}
	} else if state.Kind != migrationStateCurrent {
		path, err := databaseFilePath(database.Db)
		if err != nil {
			return err
		}
		if state.Kind != migrationStateLegacyNumbering {
			return refuseToStart(state, path, migrationSource, nil)
		}
		aside, err := setAsideDatabase(database, path)
		if err != nil {
			return refuseToStart(state, path, migrationSource, err)
		}
		slog.Warn(
			"set this machine's database aside and started on a fresh one: the schema "+
				"version recorded in it is from the migration numbering used before #1758, "+
				"which no migration can carry forward. Nothing was deleted: the old database "+
				"is in the renamed file, and the Quark comes back at first-run setup.",
			"reason", state.Reason, "database", path, "setAside", aside,
		)
	}

	driver, err := sqlite.WithInstance(database.Db, &sqlite.Config{})
	if err != nil {
		return fmt.Errorf("failed to create sqlite driver: %w", err)
	}
	m, err := migrate.NewWithInstance("iofs", migrationSource, "sqlite", driver)
	if err != nil {
		return fmt.Errorf("failed to create migrate instance: %w", err)
	}
	// ErrNoChange just means the schema is already at the latest migration.
	if err := m.Up(); err != nil && !errors.Is(err, migrate.ErrNoChange) {
		return fmt.Errorf("failed to run migrations: %w", err)
	}
	return nil
}

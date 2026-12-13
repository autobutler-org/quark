// Package db is Quark's PostgreSQL database layer. It holds the connection
// pool, the embedded SQL migrations under migrations/, and the query methods
// sqlc generates from sql/queries/. Code outside this package reaches the
// database through the Querier interface handed out by NewQueries and InTx.
package db

import (
	"context"
	"database/sql"
	"fmt"
)

type DatabaseSqlc struct {
	Db      *sql.DB
	Queries Querier
}

// NewQueries returns the generated PostgreSQL queries bound to sqlDB.
func NewQueries(sqlDB *sql.DB) Querier {
	return New(sqlDB)
}

// InTx runs fn against queries bound to one transaction on sqlDB, committing
// only if fn returns nil. An error from fn rolls the transaction back and comes
// back as it is, so callers can still match it with errors.Is; a panic in fn
// rolls back too and keeps unwinding.
func InTx(ctx context.Context, sqlDB *sql.DB, fn func(Querier) error) error {
	tx, err := sqlDB.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin transaction: %w", err)
	}
	// A no-op once Commit has run.
	defer tx.Rollback()
	if err := fn(New(tx)); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit transaction: %w", err)
	}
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

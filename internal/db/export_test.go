package db

import (
	"context"
	"database/sql"
)

// MoveTestHooks exposes moveTestHooks to external db_test integration tests.
type MoveTestHooks struct {
	BeforeVerify func(ctx context.Context, conn *sql.Conn, table string) error
	BeforeCommit func(ctx context.Context, conn *sql.Conn) error
}

// MoveToPostgresWithHooks runs MoveToPostgres with optional test hooks.
func MoveToPostgresWithHooks(ctx context.Context, params MoveToPostgresParams, hooks MoveTestHooks) (MoveToPostgresResult, error) {
	return moveToPostgres(ctx, params, moveTestHooks{
		beforeVerify: hooks.BeforeVerify,
		beforeCommit: hooks.BeforeCommit,
	})
}

// ReadPostgresMigrationReceiptForTest reads the committed migration receipt from
// PostgreSQL's settings table for integration test assertions.
func ReadPostgresMigrationReceiptForTest(ctx context.Context, postgresURL string) (*SQLiteMigrationReceipt, error) {
	return readPostgresMigrationReceipt(ctx, postgresURL)
}

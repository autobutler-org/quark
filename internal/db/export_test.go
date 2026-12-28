package db

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"os/exec"

	"github.com/jackc/pgx/v5"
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

// MigrateBelowLatestForTest migrates the empty schema at postgresURL to the
// version `behind` migrations before this build's latest, as an older build
// would have left it, and returns that version.
func MigrateBelowLatestForTest(ctx context.Context, postgresURL string, behind int) (int64, error) {
	config, err := pgx.ParseConfig(postgresURL)
	if err != nil {
		return 0, err
	}
	migrations, err := embeddedMigrations()
	if err != nil {
		return 0, err
	}
	migrations = migrations[:len(migrations)-behind]
	pool := openPostgresPool(*config)
	defer pool.Close()
	return migrations[len(migrations)-1].Version, runMigrations(ctx, pool, config.Database, "test", migrations)
}

// DumpForTest writes a full custom-format pg_dump of the schema at
// postgresURL to dest, as a snapshot backup does, whatever its version.
func DumpForTest(ctx context.Context, postgresURL, dest string) error {
	config, err := pgx.ParseConfig(postgresURL)
	if err != nil {
		return err
	}
	pool := openPostgresPool(*config)
	defer pool.Close()
	info, err := PostgresConnectionInfo(ctx, pool)
	if err != nil {
		return err
	}
	args := appendBundlePGConnArgs([]string{"--format=custom", "--no-owner", "--no-acl", "--schema=" + info.Schema, "--file=" + dest}, info)
	cmd := exec.CommandContext(ctx, "pg_dump", args...)
	cmd.Env = append(os.Environ(), bundlePGEnv(info)...)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("pg_dump: %s (%w)", out, err)
	}
	return nil
}

// ListPhotosByContentHashesSQL is the statement behind
// [Queries.ListPhotosByContentHashes], for a test that reads its plan.
const ListPhotosByContentHashesSQL = listPhotosByContentHashes

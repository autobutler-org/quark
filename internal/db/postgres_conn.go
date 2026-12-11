package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5/stdlib"
)

// PostgresConnInfo holds the connection parameters and active schema of a live
// PostgreSQL pool so external tools such as pg_dump and pg_restore can connect
// to the same database and schema. Password is never formatted into errors or
// command-line arguments; callers pass it through PGPASSWORD.
type PostgresConnInfo struct {
	Host     string
	Port     uint16
	Database string
	User     string
	Password string
	Schema   string
	SSLMode  string
}

// PostgresConnectionInfo extracts the connection parameters and active schema
// of sqlDB. It returns an error when sqlDB is not connected to PostgreSQL.
func PostgresConnectionInfo(ctx context.Context, sqlDB *sql.DB) (PostgresConnInfo, error) {
	if sqlDB == nil || BackendOf(sqlDB) != Postgres {
		return PostgresConnInfo{}, errors.New("connection info is only available for a PostgreSQL database")
	}
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return PostgresConnInfo{}, fmt.Errorf("acquire PostgreSQL connection: %w", err)
	}
	defer conn.Close()

	var info PostgresConnInfo
	if err := conn.QueryRowContext(ctx, `SELECT current_schema()`).Scan(&info.Schema); err != nil {
		return PostgresConnInfo{}, fmt.Errorf("read current PostgreSQL schema: %w", err)
	}
	if err := conn.Raw(func(driverConn any) error {
		stdlibConn, ok := driverConn.(*stdlib.Conn)
		if !ok {
			return errors.New("unexpected database driver connection type")
		}
		cfg := stdlibConn.Conn().Config()
		info.Host = cfg.Host
		info.Port = cfg.Port
		info.Database = cfg.Database
		info.User = cfg.User
		info.Password = cfg.Password
		if cfg.TLSConfig == nil {
			info.SSLMode = "disable"
		}
		return nil
	}); err != nil {
		return PostgresConnInfo{}, fmt.Errorf("read PostgreSQL connection config: %w", err)
	}
	return info, nil
}

// AdvancePostgresIdentities moves each identity sequence on the named tables
// past its current maximum id, for use after a data-only restore.
func AdvancePostgresIdentities(ctx context.Context, sqlDB *sql.DB, tables []string) error {
	if sqlDB == nil || BackendOf(sqlDB) != Postgres {
		return nil
	}
	tx, err := sqlDB.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin sequence update: %w", err)
	}
	defer tx.Rollback()
	for _, table := range tables {
		if err := advanceIdentities(ctx, tx, table); err != nil {
			return fmt.Errorf("advance identity sequences for %s: %w", table, err)
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit sequence update: %w", err)
	}
	return nil
}

package db

import (
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"slices"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/jackc/pgx/v5"
)

// DumpSQLite writes a consistent, standalone copy of liveDB to destPath using
// SQLite's VACUUM INTO statement. The dump is written to a temp file in the
// same directory, synced, and renamed into place so an interrupted dump leaves
// any previous file intact.
func DumpSQLite(ctx context.Context, liveDB *sql.DB, destPath string) error {
	if liveDB == nil {
		return errors.New("dump SQLite: database is nil")
	}
	if err := RequireSQLite(liveDB, "SQLite database dump", 4607); err != nil {
		return err
	}
	dir := filepath.Dir(destPath)
	base := filepath.Base(destPath)
	tmpPath := filepath.Join(dir, storageutil.WriteTempPrefix+rand.Text()+"-"+base)
	defer os.Remove(tmpPath)

	if _, err := liveDB.ExecContext(ctx, `VACUUM INTO ?`, tmpPath); err != nil {
		return fmt.Errorf("vacuum into %s: %w", base, err)
	}
	if err := storageutil.SyncFile(tmpPath); err != nil {
		return fmt.Errorf("flush %s: %w", base, err)
	}
	if err := os.Rename(tmpPath, destPath); err != nil {
		return fmt.Errorf("replace %s: %w", base, err)
	}
	if err := storageutil.SyncDir(dir); err != nil {
		return fmt.Errorf("flush %s directory: %w", base, err)
	}
	return nil
}

// RestoreSQLite replaces every non-derived table in liveDB with the rows from
// the standalone SQLite dump at dumpPath in a single atomic transaction.
func RestoreSQLite(ctx context.Context, liveDB *sql.DB, dumpPath string) error {
	if liveDB == nil {
		return errors.New("restore SQLite: database is nil")
	}
	if err := RequireSQLite(liveDB, "SQLite database restore", 4607); err != nil {
		return err
	}
	source, err := openReadOnlySQLiteDump(dumpPath)
	if err != nil {
		return err
	}
	defer source.Close()

	sourceTx, err := source.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return fmt.Errorf("begin reading dump: %w", err)
	}
	defer sourceTx.Rollback()

	conn, err := liveDB.Conn(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()

	tables, err := sqliteTables(ctx, conn)
	if err != nil {
		return err
	}
	if _, err := conn.ExecContext(ctx, `BEGIN IMMEDIATE`); err != nil {
		return fmt.Errorf("begin SQLite restore: %w", err)
	}
	committed := false
	defer func() {
		if !committed {
			_, _ = conn.ExecContext(context.WithoutCancel(ctx), `ROLLBACK`)
		}
	}()
	if _, err := conn.ExecContext(ctx, `PRAGMA defer_foreign_keys = ON`); err != nil {
		return err
	}
	for _, table := range tables {
		if _, err := conn.ExecContext(ctx, `DELETE FROM `+pgx.Identifier{table}.Sanitize()); err != nil {
			return fmt.Errorf("empty %s: %w", table, err)
		}
	}
	for _, table := range tables {
		if slices.Contains(rebuiltTables, table) {
			continue
		}
		if err := copyIntoSQLite(ctx, sourceTx, conn, table); err != nil {
			return err
		}
	}
	if _, err := conn.ExecContext(ctx, `COMMIT`); err != nil {
		return fmt.Errorf("commit SQLite restore: %w", err)
	}
	committed = true
	return nil
}

// openReadOnlySQLiteDump verifies dumpPath exists (without exposing its host
// directory in missing-file errors) and opens it read-only.
func openReadOnlySQLiteDump(dumpPath string) (*sql.DB, error) {
	filename := filepath.Base(dumpPath)
	absPath, err := filepath.Abs(dumpPath)
	if err != nil {
		return nil, err
	}
	if _, err := os.Stat(absPath); err != nil {
		if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
			err = pathErr.Err
		}
		if errors.Is(err, fs.ErrNotExist) {
			return nil, fmt.Errorf("%s not found on device: %w", filename, fs.ErrNotExist)
		}
		return nil, fmt.Errorf("read %s on device: %w", filename, err)
	}
	uri := url.URL{Scheme: "file", Path: absPath, RawQuery: "mode=ro"}
	dumpDB, err := sql.Open("sqlite", DSN(uri.String()))
	if err != nil {
		return nil, fmt.Errorf("open %s: %w", filename, err)
	}
	return dumpDB, nil
}

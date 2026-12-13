package db

import (
	"bufio"
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// A bundle's database is a custom-format PostgreSQL dump written by pg_dump
// and restored by pg_restore (#3838, #4609). ImportDatabase also accepts a
// legacy SQLite bundle file and imports it through MoveToPostgres.

// ExportDatabaseParams names the PostgreSQL database to export and the dump
// file to write.
type ExportDatabaseParams struct {
	// Source is the PostgreSQL database the install runs on.
	Source Config
	// Dest is the dump file to create. It must not exist yet.
	Dest string
}

// ImportDatabaseParams names a bundle's database file and the PostgreSQL
// database to fill.
type ImportDatabaseParams struct {
	// BundleDB is the database dump taken out of a bundle.
	BundleDB string
	// Target is the PostgreSQL database the new install runs on.
	Target Config
}

// CopyDatabaseResult is every table a bundle export or import processed, in
// dependency order, with its row count.
type CopyDatabaseResult struct {
	Tables  []MovedTable
	Elapsed time.Duration
}

// ExportDatabase writes a custom-format pg_dump of Source to Dest (excluding
// derived data in rebuiltTables) and reports each table's row count. Source is
// not modified.
func ExportDatabase(ctx context.Context, params ExportDatabaseParams) (CopyDatabaseResult, error) {
	start := time.Now()
	if _, err := os.Stat(params.Dest); err == nil {
		return CopyDatabaseResult{}, fmt.Errorf("%s already exists; the export writes a new file", params.Dest)
	}
	pgDumpBin, err := exec.LookPath("pg_dump")
	if err != nil {
		return CopyDatabaseResult{}, fmt.Errorf("pg_dump not found on PATH: install postgresql-client so pg_dump is available (%w)", err)
	}

	pgConfig, err := pgx.ParseConfig(params.Source.PostgresURL)
	if err != nil {
		return CopyDatabaseResult{}, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	pgConfig.RuntimeParams["timezone"] = "UTC"
	source := openPostgresPool(*pgConfig)
	defer source.Close()

	if err := requireCurrentPostgresSchema(ctx, source); err != nil {
		return CopyDatabaseResult{}, err
	}
	info, err := PostgresConnectionInfo(ctx, source)
	if err != nil {
		return CopyDatabaseResult{}, err
	}

	tables, err := countPostgresTables(ctx, source)
	if err != nil {
		return CopyDatabaseResult{}, err
	}

	args := []string{"--format=custom", "--no-owner", "--no-acl"}
	args = appendBundlePGConnArgs(args, info)
	if info.Schema != "" {
		args = append(args, "--schema="+info.Schema)
	}
	for _, rebuilt := range rebuiltTables {
		if info.Schema != "" {
			args = append(args, "--exclude-table-data="+info.Schema+"."+rebuilt)
		} else {
			args = append(args, "--exclude-table-data="+rebuilt)
		}
	}
	args = append(args, "--file="+params.Dest)

	cmd := exec.CommandContext(ctx, pgDumpBin, args...)
	cmd.Env = append(os.Environ(), bundlePGEnv(info)...)
	if output, err := cmd.CombinedOutput(); err != nil {
		_ = os.Remove(params.Dest)
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return CopyDatabaseResult{}, fmt.Errorf("pg_dump failed: %s (%w)", msg, err)
		}
		return CopyDatabaseResult{}, fmt.Errorf("pg_dump failed: %w", err)
	}

	return CopyDatabaseResult{Tables: tables, Elapsed: time.Since(start)}, nil
}

// ImportDatabase fills a new, uninitialized PostgreSQL database from BundleDB
// inside a single transaction. A target with an account is refused before
// anything changes. Legacy SQLite bundle files are imported via MoveToPostgres.
func ImportDatabase(ctx context.Context, params ImportDatabaseParams) (CopyDatabaseResult, error) {
	start := time.Now()
	if err := RequireUninitialized(ctx, params.Target); err != nil {
		return CopyDatabaseResult{}, err
	}

	if isSQLiteFile(params.BundleDB) {
		moved, err := MoveToPostgres(ctx, MoveToPostgresParams{
			SQLitePath:  params.BundleDB,
			PostgresURL: params.Target.PostgresURL,
		})
		return CopyDatabaseResult{Tables: moved.Tables, Elapsed: time.Since(start)}, err
	}

	pgRestoreBin, err := exec.LookPath("pg_restore")
	if err != nil {
		return CopyDatabaseResult{}, fmt.Errorf("pg_restore not found on PATH: install postgresql-client so pg_restore is available (%w)", err)
	}

	pgConfig, err := pgx.ParseConfig(params.Target.PostgresURL)
	if err != nil {
		return CopyDatabaseResult{}, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	pgConfig.RuntimeParams["timezone"] = "UTC"
	target := openPostgresPool(*pgConfig)
	defer target.Close()

	info, err := PostgresConnectionInfo(ctx, target)
	if err != nil {
		return CopyDatabaseResult{}, err
	}

	dumpSchema, err := inspectDumpSchema(ctx, pgRestoreBin, params.BundleDB)
	if err != nil {
		return CopyDatabaseResult{}, err
	}

	if dumpSchema == "" || dumpSchema == info.Schema {
		args := []string{"--no-owner", "--no-acl", "--single-transaction", "--exit-on-error", "--clean", "--if-exists"}
		args = appendBundlePGConnArgs(args, info)
		if info.Schema != "" {
			args = append(args, "--schema="+info.Schema)
		}
		args = append(args, params.BundleDB)
		cmd := exec.CommandContext(ctx, pgRestoreBin, args...)
		cmd.Env = append(os.Environ(), bundlePGEnv(info)...)
		if output, err := cmd.CombinedOutput(); err != nil {
			msg := strings.TrimSpace(string(output))
			if msg != "" {
				return CopyDatabaseResult{}, fmt.Errorf("pg_restore failed: %s (%w)", msg, err)
			}
			return CopyDatabaseResult{}, fmt.Errorf("pg_restore failed: %w", err)
		}
		if err := migratePostgres(*pgConfig); err != nil {
			return CopyDatabaseResult{}, err
		}
	} else {
		if err := importAcrossSchemas(ctx, pgRestoreBin, *pgConfig, target, info, dumpSchema, params.BundleDB); err != nil {
			return CopyDatabaseResult{}, err
		}
	}

	tables, err := countPostgresTables(ctx, target)
	if err != nil {
		return CopyDatabaseResult{}, err
	}
	return CopyDatabaseResult{Tables: tables, Elapsed: time.Since(start)}, nil
}

// RequireUninitialized returns an error when the PostgreSQL database already
// has an account in it. A database with no users table, or zero users, is
// uninitialized. It reads and never writes.
func RequireUninitialized(ctx context.Context, config Config) error {
	pgConfig, err := pgx.ParseConfig(config.PostgresURL)
	if err != nil {
		return fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	pool := openPostgresPool(*pgConfig)
	defer pool.Close()
	return refuseAccounts(ctx, pool)
}

func requireCurrentPostgresSchema(ctx context.Context, sqlDB *sql.DB) error {
	migs, err := embeddedMigrations()
	if err != nil {
		return err
	}
	latest := migs[len(migs)-1].Version
	var current int64
	if err := sqlDB.QueryRowContext(ctx, `SELECT COALESCE(MAX(version), 0) FROM quark_migrations`).Scan(&current); err != nil {
		return fmt.Errorf("the PostgreSQL database has no quark_migrations version Quark can read (%w): is it a Quark database?", err)
	}
	if current != latest {
		return fmt.Errorf("the PostgreSQL database is at schema version %d, and this build exports version %d. Start this "+
			"build of Quark once so it migrates the database, stop it, and run this again", current, latest)
	}
	return nil
}

func countPostgresTables(ctx context.Context, sqlDB *sql.DB) ([]MovedTable, error) {
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	names, _, err := postgresTablesAndRefs(ctx, conn)
	if err != nil {
		return nil, err
	}
	tables := make([]MovedTable, 0, len(names))
	for _, table := range names {
		rebuilt := slices.Contains(rebuiltTables, table)
		var count int64
		if !rebuilt {
			if err := conn.QueryRowContext(ctx, `SELECT COUNT(*) FROM `+pgx.Identifier{table}.Sanitize()).Scan(&count); err != nil {
				return nil, fmt.Errorf("failed to count %s: %w", table, err)
			}
		}
		tables = append(tables, MovedTable{Table: table, Rows: count, Rebuilt: rebuilt})
	}
	return tables, nil
}

func isSQLiteFile(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	var magic [16]byte
	n, err := io.ReadFull(f, magic[:])
	return err == nil && n == len(sqliteHeaderMagic) && bytes.Equal(magic[:], sqliteHeaderMagic)
}

// inspectDumpSchema reads pg_restore --list output to find the schema name
// recorded in a custom-format dump's TABLE DATA entries.
func inspectDumpSchema(ctx context.Context, pgRestoreBin, dumpPath string) (string, error) {
	cmd := exec.CommandContext(ctx, pgRestoreBin, "--list", dumpPath)
	output, err := cmd.CombinedOutput()
	if err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return "", fmt.Errorf("inspect bundle dump failed: %s (%w)", msg, err)
		}
		return "", fmt.Errorf("inspect bundle dump failed: %w", err)
	}
	scanner := bufio.NewScanner(bytes.NewReader(output))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, ";") {
			continue
		}
		// Format: "<id>; <oid> <oid> TABLE DATA <schema> <table> <owner>"
		if _, after, ok := strings.Cut(line, " TABLE DATA "); ok {
			fields := strings.Fields(after)
			if len(fields) >= 2 {
				return fields[0], nil
			}
		}
	}
	return "", nil
}

// importAcrossSchemas restores a custom-format dump taken from dumpSchema into
// a different schema info.Schema by migrating target first, truncating its
// user tables, and replaying the rewritten data-only SQL stream through psql in
// a single transaction.
func importAcrossSchemas(ctx context.Context, pgRestoreBin string, pgConfig pgx.ConnConfig, target *sql.DB, info PostgresConnInfo, dumpSchema, dumpPath string) error {
	psqlBin, err := exec.LookPath("psql")
	if err != nil {
		return fmt.Errorf("psql not found on PATH: install postgresql-client so cross-schema bundle import is available (%w)", err)
	}
	if err := migratePostgres(pgConfig); err != nil {
		return err
	}

	conn, err := target.Conn(ctx)
	if err != nil {
		return err
	}
	tableNames, _, err := postgresTablesAndRefs(ctx, conn)
	conn.Close()
	if err != nil {
		return err
	}

	dumpCmd := exec.CommandContext(ctx, pgRestoreBin, "--data-only", "--no-owner", "--no-acl", "--file=-", dumpPath)
	sqlBytes, err := dumpCmd.Output()
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) && len(exitErr.Stderr) > 0 {
			return fmt.Errorf("pg_restore data export failed: %s (%w)", strings.TrimSpace(string(exitErr.Stderr)), err)
		}
		return fmt.Errorf("pg_restore data export failed: %w", err)
	}

	var script bytes.Buffer
	fmt.Fprintf(&script, "SET search_path = %s;\n", pgx.Identifier{info.Schema}.Sanitize())
	if len(tableNames) > 0 {
		quoted := make([]string, len(tableNames))
		for i, t := range tableNames {
			quoted[i] = pgx.Identifier{info.Schema, t}.Sanitize()
		}
		fmt.Fprintf(&script, "TRUNCATE %s RESTART IDENTITY CASCADE;\n", strings.Join(quoted, ", "))
	}
	script.WriteString("SET session_replication_role = replica;\n")
	rewriteDataOnlySQL(&script, bytes.NewReader(sqlBytes), dumpSchema, info.Schema)
	script.WriteString("SET session_replication_role = DEFAULT;\n")

	args := []string{"--single-transaction", "--set", "ON_ERROR_STOP=1"}
	args = appendBundlePGConnArgs(args, info)
	psqlCmd := exec.CommandContext(ctx, psqlBin, args...)
	psqlCmd.Env = append(os.Environ(), bundlePGEnv(info)...)
	psqlCmd.Stdin = &script
	if output, err := psqlCmd.CombinedOutput(); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return fmt.Errorf("psql restore failed: %s (%w)", msg, err)
		}
		return fmt.Errorf("psql restore failed: %w", err)
	}
	return nil
}

// rewriteDataOnlySQL copies a pg_restore --data-only SQL stream from src to
// dst, replacing dumpSchema with targetSchema only on SQL statement lines
// (never inside COPY ... \. data blocks) and skipping migration bookkeeping
// tables.
func rewriteDataOnlySQL(dst *bytes.Buffer, src io.Reader, dumpSchema, targetSchema string) {
	scanner := bufio.NewScanner(src)
	scanner.Buffer(make([]byte, 64*1024), 64*1024*1024)
	inCopy := false
	skipCopy := false
	srcPrefix := dumpSchema + "."
	dstPrefix := targetSchema + "."
	quotedSrcPrefix := pgx.Identifier{dumpSchema}.Sanitize() + "."
	quotedDstPrefix := pgx.Identifier{targetSchema}.Sanitize() + "."

	for scanner.Scan() {
		line := scanner.Text()
		if inCopy {
			if line == `\.` {
				inCopy = false
				if skipCopy {
					skipCopy = false
					continue
				}
			}
			if !skipCopy {
				dst.WriteString(line)
				dst.WriteByte('\n')
			}
			continue
		}

		if strings.HasPrefix(line, "COPY ") && strings.HasSuffix(line, " FROM stdin;") {
			inCopy = true
			if strings.Contains(line, srcPrefix+"quark_migrations ") ||
				strings.Contains(line, srcPrefix+"schema_migrations ") ||
				strings.Contains(line, quotedSrcPrefix+"quark_migrations ") ||
				strings.Contains(line, quotedSrcPrefix+"schema_migrations ") {
				skipCopy = true
				continue
			}
		}

		rewritten := strings.ReplaceAll(line, quotedSrcPrefix, quotedDstPrefix)
		rewritten = strings.ReplaceAll(rewritten, srcPrefix, dstPrefix)
		dst.WriteString(rewritten)
		dst.WriteByte('\n')
	}
}

func appendBundlePGConnArgs(args []string, info PostgresConnInfo) []string {
	if info.Host != "" {
		args = append(args, "--host="+info.Host)
	}
	if info.Port > 0 {
		args = append(args, "--port="+strconv.Itoa(int(info.Port)))
	}
	if info.User != "" {
		args = append(args, "--username="+info.User)
	}
	if info.Database != "" {
		args = append(args, "--dbname="+info.Database)
	}
	return args
}

func bundlePGEnv(info PostgresConnInfo) []string {
	var env []string
	if info.Password != "" {
		env = append(env, "PGPASSWORD="+info.Password)
	}
	if info.SSLMode != "" {
		env = append(env, "PGSSLMODE="+info.SSLMode)
	}
	return env
}

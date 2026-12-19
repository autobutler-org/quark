package backup

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const backupPostgresFilename = "postgres_backup.dump"

var (
	// ErrPostgresToolsNotFound reports that pg_dump or pg_restore is not
	// installed on PATH.
	ErrPostgresToolsNotFound = errors.New("PostgreSQL client tools (pg_dump/pg_restore) not found on PATH")
	// ErrPostgresRestoreRoleRequired reports a drive that does not have the
	// snapshot-backup role.
	ErrPostgresRestoreRoleRequired = errors.New("a PostgreSQL backup is restored only from a drive with the snapshot-backup role")
)

type pgCommandRunner struct {
	lookPath func(name string) (string, error)
	run      func(ctx context.Context, name string, args []string, env []string) ([]byte, error)
	runStdin func(ctx context.Context, name string, args []string, env []string, stdin io.Reader) ([]byte, error)
	connInfo func(ctx context.Context, sqlDB *sql.DB) (db.PostgresConnInfo, error)
}

var pgRunner = pgCommandRunner{
	lookPath: exec.LookPath,
	run: func(ctx context.Context, name string, args []string, env []string) ([]byte, error) {
		cmd := exec.CommandContext(ctx, name, args...)
		cmd.Env = append(os.Environ(), env...)
		return cmd.CombinedOutput()
	},
	runStdin: func(ctx context.Context, name string, args []string, env []string, stdin io.Reader) ([]byte, error) {
		cmd := exec.CommandContext(ctx, name, args...)
		cmd.Env = append(os.Environ(), env...)
		cmd.Stdin = stdin
		return cmd.CombinedOutput()
	},
	connInfo: db.PostgresConnectionInfo,
}

// FindPostgresTools reports the resolved paths of pg_dump and pg_restore on
// PATH. Missing tools return an empty string.
func FindPostgresTools() (pgDump, pgRestore string) {
	if p, err := pgRunner.lookPath("pg_dump"); err == nil {
		pgDump = p
	}
	if p, err := pgRunner.lookPath("pg_restore"); err == nil {
		pgRestore = p
	}
	return pgDump, pgRestore
}

// ExportPostgres writes a custom-format pg_dump of liveDB to
// postgres_backup.dump in targetDir and returns its path. A failed export
// leaves any previous backup intact.
func ExportPostgres(ctx context.Context, liveDB *sql.DB, targetDir string) (string, error) {
	return exportPostgresDump(ctx, liveDB, targetDir, backupPostgresFilename, nil, nil)
}

// ImportPostgres restores postgres_backup.dump from backupDir into liveDB
// using pg_restore in a single transaction.
func ImportPostgres(ctx context.Context, liveDB *sql.DB, backupDir string) error {
	return importPostgresDump(ctx, liveDB, filepath.Join(backupDir, backupPostgresFilename), nil, "")
}

// RestorePostgres restores the full PostgreSQL backup a snapshot wrote to the
// drive params.DeviceSerial names, from params.Run or the newest complete run.
func RestorePostgres(params RestorePostgresParams) (PostgresImportResult, error) {
	run, dir, cleanup, err := extractBoundDBFromDrive(params, ErrPostgresRestoreRoleRequired)
	if err != nil {
		return PostgresImportResult{}, err
	}
	defer cleanup()
	if err := ImportPostgres(params.Ctx, params.LiveDB, dir); err != nil {
		return PostgresImportResult{}, err
	}
	return PostgresImportResult{Run: run.Folder}, nil
}

// pgDumpArgs builds the argument list for pg_dump. Password is never placed in
// arguments; callers supply it via pgCommandEnv.
func pgDumpArgs(info db.PostgresConnInfo, outPath string, tables []string) []string {
	args := []string{"--format=custom", "--no-owner", "--no-acl"}
	args = appendPGConnArgs(args, info)
	if len(tables) > 0 {
		args = append(args, "--data-only")
		for _, table := range tables {
			if info.Schema != "" {
				args = append(args, "--table="+info.Schema+"."+table)
			} else {
				args = append(args, "--table="+table)
			}
		}
	} else if info.Schema != "" {
		args = append(args, "--schema="+info.Schema)
	}
	return append(args, "--file="+outPath)
}

// pgRestoreArgs builds the argument list for pg_restore. Password is never
// placed in arguments; callers supply it via pgCommandEnv.
func pgRestoreArgs(info db.PostgresConnInfo, dumpPath string) []string {
	args := []string{"--no-owner", "--no-acl", "--single-transaction", "--exit-on-error"}
	args = appendPGConnArgs(args, info)
	if info.Schema != "" {
		args = append(args, "--schema="+info.Schema)
	}
	return append(args, "--clean", "--if-exists", dumpPath)
}

func appendPGConnArgs(args []string, info db.PostgresConnInfo) []string {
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

func pgCommandEnv(info db.PostgresConnInfo) []string {
	var env []string
	if info.Password != "" {
		env = append(env, "PGPASSWORD="+info.Password)
	}
	if info.SSLMode != "" {
		env = append(env, "PGSSLMODE="+info.SSLMode)
	}
	return env
}

// exportPostgresDump runs pg_dump to a temp file in targetDir, flushes it,
// writes its binding MAC when key is non-nil, and atomically renames it to
// filename.
func exportPostgresDump(ctx context.Context, liveDB *sql.DB, targetDir, filename string, tables []string, key []byte) (string, error) {
	pgDumpBin, err := pgRunner.lookPath("pg_dump")
	if err != nil {
		return "", fmt.Errorf("%w: install postgresql-client so pg_dump is available: %v", ErrPostgresToolsNotFound, err)
	}
	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return "", err
	}

	dumpPath := filepath.Join(targetDir, filename)
	tmpPath := filepath.Join(targetDir, storageutil.WriteTempPrefix+rand.Text()+"-"+filename)
	defer os.Remove(tmpPath)

	args := pgDumpArgs(info, tmpPath, tables)
	if output, err := pgRunner.run(ctx, pgDumpBin, args, pgCommandEnv(info)); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return "", fmt.Errorf("pg_dump %s failed: %s (%w)", filename, msg, err)
		}
		return "", fmt.Errorf("pg_dump %s failed: %w", filename, err)
	}

	if err := storageutil.SyncFile(tmpPath); err != nil {
		return "", fmt.Errorf("flush %s: %w", filename, err)
	}
	if err := writeFileBinding(key, filename, tmpPath, targetDir); err != nil {
		return "", err
	}
	if err := os.Rename(tmpPath, dumpPath); err != nil {
		return "", fmt.Errorf("replace %s: %w", filename, err)
	}
	if err := storageutil.SyncDir(targetDir); err != nil {
		return "", fmt.Errorf("flush %s directory: %w", filename, err)
	}
	return dumpPath, nil
}

// checkPostgresDumpExists verifies that postgres_backup.dump is present under
// backupDir and returns its full path without leaking backupDir in errors.
func checkPostgresDumpExists(backupDir string) (string, error) {
	dumpPath := filepath.Join(backupDir, backupPostgresFilename)
	if _, err := os.Stat(dumpPath); err != nil {
		if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
			err = pathErr.Err
		}
		if errors.Is(err, fs.ErrNotExist) {
			return "", fmt.Errorf("%s not found on device: %w", backupPostgresFilename, fs.ErrNotExist)
		}
		return "", fmt.Errorf("read %s on device: %w", backupPostgresFilename, err)
	}
	return dumpPath, nil
}

// importPostgresDump runs pg_restore on dumpPath against liveDB. With tables,
// it restores only their data and first empties clearTable (when set) in the
// same transaction, so a failed restore leaves the live rows in place (#5133).
func importPostgresDump(ctx context.Context, liveDB *sql.DB, dumpPath string, tables []string, clearTable string) error {
	filename := filepath.Base(dumpPath)
	if _, err := os.Stat(dumpPath); err != nil {
		if pathErr, ok := errors.AsType[*fs.PathError](err); ok {
			err = pathErr.Err
		}
		if errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("%s not found on device: %w", filename, fs.ErrNotExist)
		}
		return fmt.Errorf("read %s on device: %w", filename, err)
	}
	pgRestoreBin, err := pgRunner.lookPath("pg_restore")
	if err != nil {
		return fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}
	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return err
	}

	if len(tables) > 0 {
		dumpSchema, err := inspectPostgresDumpSchema(ctx, pgRestoreBin, dumpPath)
		if err != nil {
			return fmt.Errorf("inspect %s: %w", filename, err)
		}
		if dumpSchema == "" {
			dumpSchema = info.Schema
		}
		return runPostgresRewrittenRestore(ctx, pgRestoreBin, info, dumpPath, dumpSchema, info.Schema, tables, clearTable, false)
	}

	args := pgRestoreArgs(info, dumpPath)
	if output, err := pgRunner.run(ctx, pgRestoreBin, args, pgCommandEnv(info)); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return fmt.Errorf("pg_restore %s failed: %s (%w)", filename, msg, err)
		}
		return fmt.Errorf("pg_restore %s failed: %w", filename, err)
	}
	return nil
}

// inspectPostgresDumpSchema reads the TOC of a custom-format dump with
// pg_restore --list and returns the schema of its TABLE DATA entries.
func inspectPostgresDumpSchema(ctx context.Context, pgRestoreBin, dumpPath string) (string, error) {
	output, err := pgRunner.run(ctx, pgRestoreBin, []string{"--list", dumpPath}, nil)
	if err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return "", fmt.Errorf("pg_restore --list failed: %s (%w)", msg, err)
		}
		return "", fmt.Errorf("pg_restore --list failed: %w", err)
	}
	return parsePostgresDumpSchema(output), nil
}

func parsePostgresDumpSchema(toc []byte) string {
	scanner := bufio.NewScanner(bytes.NewReader(toc))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, ";") {
			continue
		}
		// Format: "<id>; <oid> <oid> TABLE DATA <schema> <table> <owner>"
		if _, after, ok := strings.Cut(line, " TABLE DATA "); ok {
			fields := strings.Fields(after)
			if len(fields) >= 2 {
				return fields[0]
			}
		}
	}
	return ""
}

// runPostgresRewrittenRestore extracts tables from dumpPath in srcSchema as a
// data-only SQL script, rewrites schema qualifiers to dstSchema, and streams
// it to psql in one transaction that first deletes every row of clearTable in
// dstSchema when clearTable is set. When staging is true, triggers are left
// enabled and pg_catalog.setval calls are omitted.
func runPostgresRewrittenRestore(ctx context.Context, pgRestoreBin string, info db.PostgresConnInfo, dumpPath, srcSchema, dstSchema string, tables []string, clearTable string, staging bool) error {
	filename := filepath.Base(dumpPath)
	psqlBin, err := pgRunner.lookPath("psql")
	if err != nil {
		return fmt.Errorf("%w: install postgresql-client so psql is available: %v", ErrPostgresToolsNotFound, err)
	}

	tmpSQL, err := os.CreateTemp("", "quark-pg-restore-*.sql")
	if err != nil {
		return fmt.Errorf("create temp restore script: %w", err)
	}
	tmpSQLPath := tmpSQL.Name()
	tmpSQL.Close()
	defer os.Remove(tmpSQLPath)

	dumpArgs := []string{"--data-only"}
	if !staging {
		dumpArgs = append(dumpArgs, "--disable-triggers")
	}
	dumpArgs = append(dumpArgs, "--no-owner", "--no-acl", "--schema="+srcSchema)
	for _, table := range tables {
		dumpArgs = append(dumpArgs, "--table="+table)
	}
	dumpArgs = append(dumpArgs, "--file="+tmpSQLPath, dumpPath)
	if output, err := pgRunner.run(ctx, pgRestoreBin, dumpArgs, nil); err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return fmt.Errorf("pg_restore %s failed: %s (%w)", filename, msg, err)
		}
		return fmt.Errorf("pg_restore %s failed: %w", filename, err)
	}

	srcFile, err := os.Open(tmpSQLPath)
	if err != nil {
		return fmt.Errorf("read temp restore script: %w", err)
	}
	defer srcFile.Close()

	// The script streams to psql. BEGIN and COMMIT are written here rather
	// than through --single-transaction, which commits at end of input: a
	// rewrite that fails partway ends the stream with no COMMIT, and psql's
	// disconnect rolls back the delete and every row before it.
	pr, pw := io.Pipe()
	rewriteErr := make(chan error, 1)
	go func() {
		prelude := "BEGIN;\n"
		if clearTable != "" {
			prelude += "DELETE FROM " + quotePGIdent(dstSchema) + "." + quotePGIdent(clearTable) + ";\n"
		}
		bw := bufio.NewWriter(pw)
		_, err := bw.WriteString(prelude)
		if err == nil {
			err = rewritePostgresSQL(bw, srcFile, srcSchema, dstSchema, staging)
		}
		if err == nil {
			_, err = bw.WriteString("COMMIT;\n")
		}
		if err == nil {
			err = bw.Flush()
		}
		rewriteErr <- err
		pw.CloseWithError(err)
	}()

	psqlArgs := appendPGConnArgs([]string{"--set", "ON_ERROR_STOP=1"}, info)
	output, err := pgRunner.runStdin(ctx, psqlBin, psqlArgs, pgCommandEnv(info), pr)
	pr.CloseWithError(io.ErrClosedPipe) // unblock the writer if psql stopped reading
	if wErr := <-rewriteErr; wErr != nil && !errors.Is(wErr, io.ErrClosedPipe) {
		return fmt.Errorf("rewrite restore script: %w", wErr)
	}
	if err != nil {
		msg := strings.TrimSpace(string(output))
		if msg != "" {
			return fmt.Errorf("psql restore %s failed: %s (%w)", filename, msg, err)
		}
		return fmt.Errorf("psql restore %s failed: %w", filename, err)
	}
	return nil
}

func quotePGIdent(ident string) string {
	return `"` + strings.ReplaceAll(ident, `"`, `""`) + `"`
}

// rewritePostgresDataSQL copies a pg_restore --data-only SQL stream from src
// to dst, rewriting srcSchema qualifiers to dstSchema on non-comment SQL
// statement lines while leaving COPY ... \. data blocks untouched.
func rewritePostgresDataSQL(dst io.StringWriter, src io.Reader, srcSchema, dstSchema string) error {
	return rewritePostgresSQL(dst, src, srcSchema, dstSchema, false)
}

func rewritePostgresSQL(dst io.StringWriter, src io.Reader, srcSchema, dstSchema string, staging bool) error {
	reader := bufio.NewReader(src)
	inCopy := false
	srcPrefix := srcSchema + "."
	dstPrefix := dstSchema + "."
	quotedSrc := quotePGIdent(srcSchema) + "."
	quotedDst := quotePGIdent(dstSchema) + "."
	for {
		line, err := reader.ReadString('\n')
		if err != nil && !errors.Is(err, io.EOF) {
			return err
		}
		if line != "" {
			trimmed := strings.TrimRight(line, "\r\n")
			out := line
			switch {
			case inCopy:
				if trimmed == `\.` {
					inCopy = false
				}
			case strings.HasPrefix(trimmed, "--"):
			case staging && strings.HasPrefix(strings.TrimSpace(trimmed), "SELECT pg_catalog.setval("):
				// Staging tables are created without identity sequences.
				out = ""
			default:
				if strings.HasPrefix(trimmed, "COPY ") && strings.HasSuffix(trimmed, " FROM stdin;") {
					inCopy = true
				}
				out = strings.ReplaceAll(line, quotedSrc, quotedDst)
				out = strings.ReplaceAll(out, srcPrefix, dstPrefix)
			}
			if _, err := dst.WriteString(out); err != nil {
				return err
			}
		}
		if errors.Is(err, io.EOF) {
			break
		}
	}
	return nil
}

type postgresSubsystem struct {
	tables      []string
	occupiedSQL string
	errOccupied error
	clearTable  string
}

func restorePostgresTables(ctx context.Context, liveDB *sql.DB, backupDir string, sub postgresSubsystem) (map[string]int64, error) {
	dumpPath, err := checkPostgresDumpExists(backupDir)
	if err != nil {
		return nil, err
	}
	if _, err := pgRunner.lookPath("pg_restore"); err != nil {
		return nil, fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}

	var occupied bool
	if err := liveDB.QueryRowContext(ctx, sub.occupiedSQL).Scan(&occupied); err != nil {
		return nil, fmt.Errorf("check live tables for %s: %w", backupPostgresFilename, err)
	}
	if occupied {
		return nil, sub.errOccupied
	}

	if err := importPostgresDump(ctx, liveDB, dumpPath, sub.tables, sub.clearTable); err != nil {
		return nil, err
	}
	if err := db.AdvancePostgresIdentities(ctx, liveDB, sub.tables); err != nil {
		return nil, err
	}

	counts := make(map[string]int64, len(sub.tables))
	for _, table := range sub.tables {
		var n int64
		if err := liveDB.QueryRowContext(ctx, `SELECT COUNT(*) FROM "`+table+`"`).Scan(&n); err != nil {
			return nil, fmt.Errorf("count restored %s: %w", table, err)
		}
		counts[table] = n
	}
	return counts, nil
}

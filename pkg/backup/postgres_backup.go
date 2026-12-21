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
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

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
	return importPostgresDump(ctx, liveDB, filepath.Join(backupDir, backupPostgresFilename))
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

// importPostgresDump runs pg_restore on dumpPath against liveDB, replacing
// the whole schema in one transaction.
func importPostgresDump(ctx context.Context, liveDB *sql.DB, dumpPath string) error {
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
// data-only SQL script, rewrites schema qualifiers to the staging schema
// dstSchema, drops its pg_catalog.setval calls, and streams it to psql in
// one transaction. Triggers stay enabled: disabling them needs a superuser.
func runPostgresRewrittenRestore(ctx context.Context, pgRestoreBin string, info db.PostgresConnInfo, dumpPath, srcSchema, dstSchema string, tables []string) error {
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

	dumpArgs := []string{"--data-only", "--no-owner", "--no-acl", "--schema=" + srcSchema}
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
	// disconnect rolls back every row before it.
	pr, pw := io.Pipe()
	rewriteErr := make(chan error, 1)
	go func() {
		bw := bufio.NewWriter(pw)
		_, err := bw.WriteString("BEGIN;\n")
		if err == nil {
			err = rewritePostgresSQL(bw, srcFile, srcSchema, dstSchema, true)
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

// postgresSubsystem is the chat or the library: the tables a restore brings
// back, in foreign-key order.
type postgresSubsystem struct {
	tables []string
	// occupiedSQL is true when the live tables hold rows a restore would
	// wipe out or merge into; the restore is then refused with errOccupied.
	occupiedSQL string
	errOccupied error
	// clearTable is deleted first, and its cascade empties the rest of the
	// tables the occupied check lets through.
	clearTable string
	// replaceKeys names, for each per-account table the clear does not
	// empty, the unique key on which a live row gives way to the backup's.
	replaceKeys map[string][]string
	// keepKeys names, for a per-account table the clear does not empty, the
	// unique key on which the live row, newer than the backup, wins: the
	// backup's row and the rows under it are dropped.
	keepKeys map[string][]string
}

// postgresRestoreResult reports a staged restore: the rows it put in each
// table, and the backup's usernames with no account here.
type postgresRestoreResult struct {
	counts    map[string]int64
	unmatched []string
}

// restorePostgresTables restores sub's tables from the dump in backupDir
// onto the same accounts and groups (#5150). The tables, users and groups
// are loaded into a staging schema; a backup whose user ids or usernames
// name other accounts here, or an account still waiting for approval, is
// refused, and so is one whose restored rows name a group by an id or name
// another group has here; rows of accounts and groups that no longer exist
// are dropped or lose that reference, as their foreign keys' ON DELETE
// says; and the rest is copied into the live tables, foreign keys on, in
// one transaction.
//
// users and groups are the only tables outside sub the restored rows
// point at; a check on the catalog finds no other.
func restorePostgresTables(ctx context.Context, liveDB *sql.DB, backupDir string, sub postgresSubsystem) (postgresRestoreResult, error) {
	dumpPath, err := checkPostgresDumpExists(backupDir)
	if err != nil {
		return postgresRestoreResult{}, err
	}
	pgRestoreBin, err := pgRunner.lookPath("pg_restore")
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}
	if _, err := pgRunner.lookPath("psql"); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("%w: install postgresql-client so psql is available: %v", ErrPostgresToolsNotFound, err)
	}

	var occupied bool
	if err := liveDB.QueryRowContext(ctx, sub.occupiedSQL).Scan(&occupied); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("check live tables for %s: %w", backupPostgresFilename, err)
	}
	if occupied {
		return postgresRestoreResult{}, sub.errOccupied
	}

	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return postgresRestoreResult{}, err
	}
	liveSchema := info.Schema
	if liveSchema == "" {
		liveSchema = "public"
	}
	dumpSchema, err := inspectPostgresDumpSchema(ctx, pgRestoreBin, dumpPath)
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("inspect %s: %w", backupPostgresFilename, err)
	}
	if dumpSchema == "" {
		dumpSchema = liveSchema
	}

	unlock, err := lockStagedRestore(ctx, liveDB)
	if err != nil {
		return postgresRestoreResult{}, err
	}
	defer unlock()
	stageSchema := "quark_restore_" + strings.ToLower(rand.Text())
	if _, err := liveDB.ExecContext(ctx, `CREATE SCHEMA `+quotePGIdent(stageSchema)); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("create restore staging schema: %w", err)
	}
	defer func() {
		_, _ = liveDB.ExecContext(context.WithoutCancel(ctx), `DROP SCHEMA IF EXISTS `+quotePGIdent(stageSchema)+` CASCADE`)
	}()
	r := stagedRestore{live: quotePGIdent(liveSchema), stage: quotePGIdent(stageSchema), sub: sub}
	stageTables := append([]string{"users", "groups"}, sub.tables...)
	for _, table := range stageTables {
		if _, err := liveDB.ExecContext(ctx, fmt.Sprintf(`CREATE TABLE %s (LIKE %s)`, r.stageTable(table), r.liveTable(table))); err != nil {
			return postgresRestoreResult{}, fmt.Errorf("create staging table %s: %w", table, err)
		}
	}
	if err := runPostgresRewrittenRestore(ctx, pgRestoreBin, info, dumpPath, dumpSchema, stageSchema, stageTables); err != nil {
		return postgresRestoreResult{}, err
	}

	return r.apply(ctx, liveDB, liveSchema)
}

// stagingSchemaPatterns match the staging schemas the chat, library and
// vault restores make.
const stagingSchemaPatterns = `nspname LIKE 'quark\_restore\_%' OR nspname LIKE 'quark\_vault\_restore\_%'`

// lockRestoreTables keeps every other writer off tables in the quoted schema
// live until tx ends, so what the checks saw is still true when the rows are
// copied: no account or group is renamed, and nothing is written into the
// tables, in between (#5182). It waits for the writers already there, and
// readers, foreign-key checks among them, carry on.
//
// Raw SQL: LOCK TABLE on names built at run time, which sqlc does not express.
func lockRestoreTables(ctx context.Context, tx *sql.Tx, live string, tables []string) error {
	names := make([]string, len(tables))
	for i, table := range tables {
		names[i] = live + "." + quotePGIdent(table)
	}
	if _, err := tx.ExecContext(ctx, `LOCK TABLE `+strings.Join(names, ", ")+` IN SHARE ROW EXCLUSIVE MODE`); err != nil {
		return fmt.Errorf("lock live tables for restore: %w", err)
	}
	return nil
}

// lockStagedRestore waits for every other staged restore on this database,
// in any Quark process, to finish, and then drops the staging schemas a
// restore that crashed before its own drop left behind: they hold password
// hashes and chat rows. One another role owns, left by another Quark on this
// database, is not this role's to drop: it is logged and left for that Quark's
// next restore (#5182). Holding the lock is what makes the sweep safe, since
// no staging schema exists outside it. The lock is a session advisory lock
// on a connection of its own, so a crash releases it with the session. A
// waiter polls and gives its connection back between tries: waiting inside
// pg_advisory_lock would hold a pool connection the running restore needs.
//
// Raw SQL: advisory locks and DROP SCHEMA on names read from the catalog at
// run time are statements sqlc does not express.
func lockStagedRestore(ctx context.Context, liveDB *sql.DB) (func(), error) {
	const key = `hashtext('quark:staged-restore')`
	var conn *sql.Conn
	for {
		c, err := liveDB.Conn(ctx)
		if err != nil {
			return nil, fmt.Errorf("lock restores: %w", err)
		}
		var locked bool
		if err := c.QueryRowContext(ctx, `SELECT pg_try_advisory_lock(`+key+`)`).Scan(&locked); err != nil {
			_ = c.Close()
			return nil, fmt.Errorf("lock restores: %w", err)
		}
		if locked {
			conn = c
			break
		}
		_ = c.Close()
		select {
		case <-ctx.Done():
			return nil, fmt.Errorf("lock restores: %w", ctx.Err())
		case <-time.After(200 * time.Millisecond):
		}
	}
	unlock := func() {
		_, _ = conn.ExecContext(context.WithoutCancel(ctx), `SELECT pg_advisory_unlock(`+key+`)`)
		_ = conn.Close()
	}
	rows, err := conn.QueryContext(ctx, `
		SELECT nspname, pg_has_role(nspowner, 'USAGE') FROM pg_namespace WHERE `+stagingSchemaPatterns)
	if err == nil {
		var leftovers []string
		for rows.Next() {
			var name string
			var droppable bool
			if err = rows.Scan(&name, &droppable); err != nil {
				break
			}
			if !droppable {
				log.Printf("restore: leftover staging schema %s belongs to another database role; that role has to drop it", name)
				continue
			}
			leftovers = append(leftovers, name)
		}
		err = errors.Join(err, rows.Err(), rows.Close())
		for _, name := range leftovers {
			if err == nil {
				_, err = conn.ExecContext(ctx, `DROP SCHEMA IF EXISTS `+quotePGIdent(name)+` CASCADE`)
			}
		}
	}
	if err != nil {
		unlock()
		return nil, fmt.Errorf("drop leftover restore staging schemas: %w", err)
	}
	return unlock, nil
}

// stagedRestore copies a subsystem's staged rows into the live schema.
// live and stage are quoted schema names.
//
// Raw SQL: its statements are built at run time from the restored table list
// and from table, column and foreign-key names read from the catalog, across
// two schemas, which sqlc does not express.
type stagedRestore struct {
	live, stage string
	sub         postgresSubsystem
}

func (r stagedRestore) liveTable(name string) string  { return r.live + "." + quotePGIdent(name) }
func (r stagedRestore) stageTable(name string) string { return r.stage + "." + quotePGIdent(name) }

// pgForeignKey is one foreign key of a restored table.
type pgForeignKey struct {
	table, refTable string
	cols, refCols   []string
	// setNull is ON DELETE SET NULL; any other action drops the row.
	setNull bool
}

func (r stagedRestore) apply(ctx context.Context, liveDB *sql.DB, liveSchema string) (postgresRestoreResult, error) {
	tx, err := liveDB.BeginTx(ctx, nil)
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("begin restore transaction: %w", err)
	}
	defer tx.Rollback()

	if err := lockRestoreTables(ctx, tx, r.live, append([]string{"users", "groups"}, r.sub.tables...)); err != nil {
		return postgresRestoreResult{}, err
	}
	var occupied bool
	if err := tx.QueryRowContext(ctx, r.sub.occupiedSQL).Scan(&occupied); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("check live tables for %s: %w", backupPostgresFilename, err)
	}
	if occupied {
		return postgresRestoreResult{}, r.sub.errOccupied
	}

	liveUsers, stageUsers := r.liveTable("users"), r.stageTable("users")
	// Every backup account counts, whether or not it has rows: one that
	// lines up with no account here says the accounts were made again.
	different, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT DISTINCT su.username FROM %s AS su
		JOIN %s AS u ON (u.id = su.id) <> (u.username = su.username)
		ORDER BY 1`, stageUsers, liveUsers))
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("match backup accounts: %w", err)
	}
	pending, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT su.username FROM %s AS su
		JOIN %s AS u ON u.id = su.id AND u.username = su.username AND u.status = 'pending'
		ORDER BY 1`, stageUsers, liveUsers))
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("match backup accounts: %w", err)
	}
	if len(different) > 0 || len(pending) > 0 {
		var why []string
		if len(different) > 0 {
			why = append(why, nameList(different)+plural(len(different), " is a different account", " are different accounts"))
		}
		if len(pending) > 0 {
			why = append(why, nameList(pending)+plural(len(pending), " is", " are")+" still waiting for approval")
		}
		return postgresRestoreResult{}, fmt.Errorf("%w: on this Quark, %s", ErrBackupAccountMismatch, strings.Join(why, ", and "))
	}

	fks, err := loadPGForeignKeys(ctx, tx, liveSchema, r.sub.tables)
	if err != nil {
		return postgresRestoreResult{}, err
	}
	// Only a group the restored rows name counts: a group made again that
	// nothing restored is shared with changes nobody's access.
	var groupRefs []string
	for _, fk := range fks {
		if fk.refTable == "groups" {
			groupRefs = append(groupRefs, fmt.Sprintf("SELECT %s FROM %s", quotePGIdent(fk.cols[0]), r.stageTable(fk.table)))
		}
	}
	if len(groupRefs) > 0 {
		groups, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
			SELECT DISTINCT sg.name FROM %s AS sg
			JOIN %s AS g ON (g.id = sg.id) <> (LOWER(g.name) = LOWER(sg.name))
			WHERE sg.id IN (%s)
			ORDER BY 1`, r.stageTable("groups"), r.liveTable("groups"), strings.Join(groupRefs, " UNION ")))
		if err != nil {
			return postgresRestoreResult{}, fmt.Errorf("match backup groups: %w", err)
		}
		if len(groups) > 0 {
			return postgresRestoreResult{}, fmt.Errorf("%w: on this Quark, %s%s", ErrBackupGroupMismatch,
				nameList(groups), plural(len(groups), " is a different group", " are different groups"))
		}
	}

	unmatched, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT su.username FROM %s AS su
		WHERE NOT EXISTS (SELECT 1 FROM %s AS u WHERE u.id = su.id)
		ORDER BY 1`, stageUsers, liveUsers))
	if err != nil {
		return postgresRestoreResult{}, fmt.Errorf("list unmatched backup accounts: %w", err)
	}
	// What is left in the staged users and groups is what both sides share.
	for table, name := range map[string]string{"users": "username", "groups": "name"} {
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`
			DELETE FROM %s AS s WHERE NOT EXISTS (SELECT 1 FROM %s AS l WHERE l.id = s.id AND l.%s = s.%s)`,
			r.stageTable(table), r.liveTable(table), name, name)); err != nil {
			return postgresRestoreResult{}, fmt.Errorf("drop unmatched backup %s: %w", table, err)
		}
	}
	// A live row that wins drops the backup's before the prune, which then
	// drops the rows under it.
	for table, key := range r.sub.keepKeys {
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`DELETE FROM %s AS s USING %s AS l WHERE %s`,
			r.stageTable(table), r.liveTable(table), keyMatch(key))); err != nil {
			return postgresRestoreResult{}, fmt.Errorf("keep live %s: %w", table, err)
		}
	}
	if err := r.pruneOrphans(ctx, tx, fks); err != nil {
		return postgresRestoreResult{}, err
	}

	if _, err := tx.ExecContext(ctx, `DELETE FROM `+r.liveTable(r.sub.clearTable)); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("clear %s: %w", r.sub.clearTable, err)
	}
	for _, table := range r.sub.tables {
		key := r.sub.replaceKeys[table]
		if key == nil {
			continue
		}
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`DELETE FROM %s AS l USING %s AS s WHERE %s`,
			r.liveTable(table), r.stageTable(table), keyMatch(key))); err != nil {
			return postgresRestoreResult{}, fmt.Errorf("replace %s: %w", table, err)
		}
	}
	if err := r.renumberCollidingIDs(ctx, tx, liveSchema, fks); err != nil {
		return postgresRestoreResult{}, err
	}

	counts := make(map[string]int64, len(r.sub.tables))
	for _, table := range r.sub.tables {
		res, err := tx.ExecContext(ctx, fmt.Sprintf(`INSERT INTO %s OVERRIDING SYSTEM VALUE SELECT * FROM %s`,
			r.liveTable(table), r.stageTable(table)))
		if err != nil {
			return postgresRestoreResult{}, fmt.Errorf("restore %s: %w", table, err)
		}
		if counts[table], err = res.RowsAffected(); err != nil {
			return postgresRestoreResult{}, fmt.Errorf("count restored %s: %w", table, err)
		}
	}
	// setval is not rolled back, which leaves a sequence ahead at worst.
	if err := db.AdvancePostgresIdentities(ctx, tx, r.sub.tables); err != nil {
		return postgresRestoreResult{}, err
	}
	if err := tx.Commit(); err != nil {
		return postgresRestoreResult{}, fmt.Errorf("commit restore: %w", err)
	}
	return postgresRestoreResult{counts: counts, unmatched: unmatched}, nil
}

// pruneOrphans does to the staged rows what deleting the unmatched accounts
// would do to them here, and drops a row whose parent is in neither the
// staged rows nor, for a table the restore does not carry, the live ones.
// It repeats until a pass changes nothing, so a dropped row takes its
// children with it.
// keyMatch matches a live row l and a staged row s on key.
func keyMatch(key []string) string {
	match := make([]string, len(key))
	for i, col := range key {
		match[i] = fmt.Sprintf("l.%s = s.%s", quotePGIdent(col), quotePGIdent(col))
	}
	return strings.Join(match, " AND ")
}

// maxListedNames is how many names nameList spells out.
const maxListedNames = 5

// nameList joins names as a sentence does: "a", "a and b", "a, b and c". Past
// maxListedNames it counts the rest: "a, b, c, d, e and 7 more".
func nameList(names []string) string {
	if more := len(names) - maxListedNames; more > 0 {
		return fmt.Sprintf("%s and %d more", strings.Join(names[:maxListedNames], ", "), more)
	}
	if len(names) == 1 {
		return names[0]
	}
	return strings.Join(names[:len(names)-1], ", ") + " and " + names[len(names)-1]
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func (r stagedRestore) pruneOrphans(ctx context.Context, tx *sql.Tx, fks []pgForeignKey) error {
	staged := map[string]bool{"users": true, "groups": true}
	for _, table := range r.sub.tables {
		staged[table] = true
	}
	for changed := true; changed; {
		changed = false
		for _, fk := range fks {
			parent := r.liveTable(fk.refTable)
			if staged[fk.refTable] {
				parent = r.stageTable(fk.refTable)
			}
			present := make([]string, len(fk.cols))
			match := make([]string, len(fk.cols))
			nulls := make([]string, len(fk.cols))
			for i, col := range fk.cols {
				present[i] = "c." + quotePGIdent(col) + " IS NOT NULL"
				match[i] = fmt.Sprintf("p.%s = c.%s", quotePGIdent(fk.refCols[i]), quotePGIdent(col))
				nulls[i] = quotePGIdent(col) + " = NULL"
			}
			where := fmt.Sprintf("%s AND NOT EXISTS (SELECT 1 FROM %s AS p WHERE %s)",
				strings.Join(present, " AND "), parent, strings.Join(match, " AND "))
			stmt := fmt.Sprintf(`DELETE FROM %s AS c WHERE %s`, r.stageTable(fk.table), where)
			if fk.setNull {
				stmt = fmt.Sprintf(`UPDATE %s AS c SET %s WHERE %s`, r.stageTable(fk.table), strings.Join(nulls, ", "), where)
			}
			res, err := tx.ExecContext(ctx, stmt)
			if err != nil {
				return fmt.Errorf("drop backup rows of missing accounts from %s: %w", fk.table, err)
			}
			if n, err := res.RowsAffected(); err != nil {
				return err
			} else if n > 0 {
				changed = true
			}
		}
	}
	return nil
}

// renumberCollidingIDs gives a staged row whose identity id a kept live row
// already has a new id past both sides' highest, and moves the staged rows
// that point at it along.
func (r stagedRestore) renumberCollidingIDs(ctx context.Context, tx *sql.Tx, liveSchema string, fks []pgForeignKey) error {
	tables, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT table_name FROM information_schema.columns
		WHERE table_schema = %s AND column_name = 'id' AND is_identity = 'YES' AND table_name IN (%s)`,
		quotePGLiteral(liveSchema), quotePGLiterals(r.sub.tables)))
	if err != nil {
		return fmt.Errorf("list identity columns: %w", err)
	}
	remap := r.stageTable("quark_id_remap")
	for _, table := range tables {
		stage, live := r.stageTable(table), r.liveTable(table)
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`
			CREATE TABLE %s AS
			SELECT s.id AS old_id,
				GREATEST((SELECT COALESCE(MAX(id), 0) FROM %s), (SELECT COALESCE(MAX(id), 0) FROM %s))
					+ row_number() OVER (ORDER BY s.id) AS new_id
			FROM %s AS s WHERE EXISTS (SELECT 1 FROM %s AS l WHERE l.id = s.id)`,
			remap, stage, live, stage, live)); err != nil {
			return fmt.Errorf("renumber %s: %w", table, err)
		}
		for _, fk := range fks {
			if fk.refTable != table || len(fk.cols) != 1 || fk.refCols[0] != "id" {
				continue
			}
			col := quotePGIdent(fk.cols[0])
			if _, err := tx.ExecContext(ctx, fmt.Sprintf(`UPDATE %s AS c SET %s = m.new_id FROM %s AS m WHERE c.%s = m.old_id`,
				r.stageTable(fk.table), col, remap, col)); err != nil {
				return fmt.Errorf("renumber %s.%s: %w", fk.table, fk.cols[0], err)
			}
		}
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`UPDATE %s AS s SET id = m.new_id FROM %s AS m WHERE s.id = m.old_id; DROP TABLE %s`,
			stage, remap, remap)); err != nil {
			return fmt.Errorf("renumber %s: %w", table, err)
		}
	}
	return nil
}

// cspell:ignore confdeltype attname conkey confkey ORDINALITY attrelid attnum relnamespace conname

// loadPGForeignKeys reads the foreign keys of tables in schema from the
// catalog, so a column added by a later migration is followed without a
// list to keep up to date.
func loadPGForeignKeys(ctx context.Context, tx *sql.Tx, schema string, tables []string) ([]pgForeignKey, error) {
	rows, err := tx.QueryContext(ctx, fmt.Sprintf(`
		SELECT cl.relname, rf.relname, c.confdeltype = 'n',
			(SELECT string_agg(a.attname, ',' ORDER BY k.ord) FROM unnest(c.conkey) WITH ORDINALITY AS k(num, ord)
				JOIN pg_attribute AS a ON a.attrelid = c.conrelid AND a.attnum = k.num),
			(SELECT string_agg(a.attname, ',' ORDER BY k.ord) FROM unnest(c.confkey) WITH ORDINALITY AS k(num, ord)
				JOIN pg_attribute AS a ON a.attrelid = c.confrelid AND a.attnum = k.num)
		FROM pg_constraint AS c
		JOIN pg_class AS cl ON cl.oid = c.conrelid
		JOIN pg_namespace AS n ON n.oid = cl.relnamespace
		JOIN pg_class AS rf ON rf.oid = c.confrelid
		WHERE c.contype = 'f' AND n.nspname = %s AND cl.relname IN (%s)
		ORDER BY c.conname`, quotePGLiteral(schema), quotePGLiterals(tables)))
	if err != nil {
		return nil, fmt.Errorf("read foreign keys: %w", err)
	}
	defer rows.Close()
	var fks []pgForeignKey
	for rows.Next() {
		var fk pgForeignKey
		var cols, refCols string
		if err := rows.Scan(&fk.table, &fk.refTable, &fk.setNull, &cols, &refCols); err != nil {
			return nil, fmt.Errorf("read foreign keys: %w", err)
		}
		fk.cols, fk.refCols = strings.Split(cols, ","), strings.Split(refCols, ",")
		fks = append(fks, fk)
	}
	return fks, rows.Err()
}

func quotePGLiteral(s string) string {
	return "'" + strings.ReplaceAll(s, "'", "''") + "'"
}

func quotePGLiterals(ss []string) string {
	quoted := make([]string, len(ss))
	for i, s := range ss {
		quoted[i] = quotePGLiteral(s)
	}
	return strings.Join(quoted, ", ")
}

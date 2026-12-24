// cspell:ignore conname

package db

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
)

// A replacement Quark restores the whole database from the dump on a backup
// drive (docs/design/backup-drive-restore.md). The server is running while it
// does, so the dump never replaces the live tables' definitions: it is loaded
// into a scratch schema made at the dump's own schema version, migrated
// forward there by the embedded migrations, and then copied into the live
// tables in one transaction.
//
// Raw SQL: every statement here is built from schema and table names read
// from the catalog at run time, which sqlc does not express.

// ErrDriveRestoreAccountsExist reports a Quark that already has an account. A
// whole-Quark restore only fills an empty one; it never merges into a
// household.
var ErrDriveRestoreAccountsExist = errors.New("this Quark already has an account, so a backup cannot replace it")

// ErrDriveRestoreUnreadable reports a dump that is not a whole Quark
// database: no schema version, no tables, or a version this build has no
// migration for.
var ErrDriveRestoreUnreadable = errors.New("the database in this backup could not be read")

// DriveRestoreNewerError reports a dump made at a schema version this build
// does not know, so it comes from a newer Quark.
type DriveRestoreNewerError struct {
	// DumpVersion is the dump's highest applied migration, BuildVersion this
	// build's.
	DumpVersion  int64
	BuildVersion int64
}

func (e *DriveRestoreNewerError) Error() string {
	return fmt.Sprintf("the backup's database is at schema version %d, and this build knows up to %d",
		e.DumpVersion, e.BuildVersion)
}

// driveRestoreSkippedTables are left empty by a restore. Sessions, pending
// codes and lockouts belong to the Quark that is gone, and every device signs
// in again. jobs holds the backup that was running when the dump was taken,
// which must never run here. The uploads are of files that are not here, and
// the two indexes are rebuilt from the files as they land, as rebuiltTables
// says.
var driveRestoreSkippedTables = []string{
	"auth_pending_codes", "connected_devices", "download_tokens", "file_content", "file_index", "jobs",
	"login_guard_known", "login_guard_records", "sessions", "upload_group_reservations", "upload_sessions",
}

// DriveRestoreDump is what [InspectDriveRestoreDump] read from a dump.
type DriveRestoreDump struct {
	// SchemaVersion is the dump's highest applied migration.
	SchemaVersion int64
	// AuthSaltSecret is the dump's own authSaltSecret settings value, "" when
	// it has none. The snapshot's binding is keyed from it.
	AuthSaltSecret string
	// Accounts counts every account; Admins names the active admins.
	Accounts int64
	Admins   []string
}

// InspectDriveRestoreDump reads the accounts and settings of the dump at
// dumpPath without touching a live table. It refuses a dump from a newer
// Quark with a [*DriveRestoreNewerError].
func InspectDriveRestoreDump(ctx context.Context, config Config, dumpPath string) (DriveRestoreDump, error) {
	stage, err := stageDriveRestoreDump(ctx, config, dumpPath, []string{"settings", "users"})
	if err != nil {
		return DriveRestoreDump{}, err
	}
	defer stage.close()

	result := DriveRestoreDump{SchemaVersion: stage.version, Admins: []string{}}
	err = stage.pool.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = 'authSaltSecret'`).Scan(&result.AuthSaltSecret)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return DriveRestoreDump{}, fmt.Errorf("read the backup's settings: %w", err)
	}
	if err := stage.pool.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&result.Accounts); err != nil {
		return DriveRestoreDump{}, fmt.Errorf("count the backup's accounts: %w", err)
	}
	rows, err := stage.pool.QueryContext(ctx,
		`SELECT username FROM users WHERE is_admin = 1 AND status = 'active' ORDER BY username`)
	if err != nil {
		return DriveRestoreDump{}, fmt.Errorf("list the backup's admins: %w", err)
	}
	if result.Admins, err = scanStrings(rows); err != nil {
		return DriveRestoreDump{}, fmt.Errorf("list the backup's admins: %w", err)
	}
	return result, nil
}

// ApplyDriveRestoreDump replaces this Quark's database with the dump at
// dumpPath, migrated forward to this build's schema. One transaction locks
// users, refuses with [ErrDriveRestoreAccountsExist] when an account exists,
// empties every table, copies the dump's rows in, leaves
// driveRestoreSkippedTables empty, and runs finish before it commits; an
// error from any of them changes nothing.
func ApplyDriveRestoreDump(ctx context.Context, config Config, dumpPath string, finish func(context.Context, *sql.Tx) error) error {
	stage, err := stageDriveRestoreDump(ctx, config, dumpPath, nil)
	if err != nil {
		return err
	}
	defer stage.close()

	live := openPostgresPool(stage.liveConfig)
	defer live.Close()
	conn, err := live.Conn(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()
	tables, _, err := postgresTablesAndRefs(ctx, conn)
	if err != nil {
		return err
	}

	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin the restore: %w", err)
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `LOCK TABLE users IN EXCLUSIVE MODE`); err != nil {
		return fmt.Errorf("lock the accounts: %w", err)
	}
	var accounts int64
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&accounts); err != nil {
		return fmt.Errorf("count the accounts: %w", err)
	}
	if accounts > 0 {
		return ErrDriveRestoreAccountsExist
	}

	quoted := make([]string, len(tables))
	for i, table := range tables {
		quoted[i] = pgx.Identifier{table}.Sanitize()
	}
	if _, err := tx.ExecContext(ctx, `TRUNCATE `+strings.Join(quoted, ", ")+` RESTART IDENTITY CASCADE`); err != nil {
		return fmt.Errorf("empty the tables: %w", err)
	}
	for _, table := range tables {
		if slices.Contains(driveRestoreSkippedTables, table) {
			continue
		}
		rows, err := tx.QueryContext(ctx, `
			SELECT column_name FROM information_schema.columns
			WHERE table_schema = current_schema() AND table_name = $1 AND is_generated = 'NEVER'
			ORDER BY ordinal_position`, table)
		if err != nil {
			return fmt.Errorf("read the columns of %s: %w", table, err)
		}
		columns, err := scanStrings(rows)
		if err != nil {
			return fmt.Errorf("read the columns of %s: %w", table, err)
		}
		for i, column := range columns {
			columns[i] = pgx.Identifier{column}.Sanitize()
		}
		list := strings.Join(columns, ", ")
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(`INSERT INTO %s (%s) SELECT %s FROM %s`,
			pgx.Identifier{table}.Sanitize(), list, list, pgx.Identifier{stage.schema, table}.Sanitize())); err != nil {
			return fmt.Errorf("restore %s: %w", table, err)
		}
		if err := advanceIdentities(ctx, tx, table); err != nil {
			return fmt.Errorf("move the id sequence of %s past its rows: %w", table, err)
		}
	}
	if finish != nil {
		if err := finish(ctx, tx); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit the restore: %w", err)
	}
	return nil
}

// stagedDriveRestore is a dump loaded into a scratch schema at this build's
// schema version.
type stagedDriveRestore struct {
	schema     string
	version    int64
	pool       *sql.DB
	liveConfig pgx.ConnConfig
	drop       func()
}

func (s *stagedDriveRestore) close() {
	_ = s.pool.Close()
	s.drop()
}

// stageDriveRestoreDump loads the dump's rows of the named tables, or of
// every table when only is empty, into a new scratch schema and migrates it
// to this build's version. The schema is first migrated to the dump's own
// version, so each row lands in the table shape it was dumped from, and the
// embedded migrations then carry an older dump forward exactly as a start
// of this build would have.
func stageDriveRestoreDump(ctx context.Context, config Config, dumpPath string, only []string) (*stagedDriveRestore, error) {
	pgRestoreBin, err := exec.LookPath("pg_restore")
	if err != nil {
		return nil, fmt.Errorf("pg_restore not found on PATH: install postgresql-client (%w)", err)
	}
	psqlBin, err := exec.LookPath("psql")
	if err != nil {
		return nil, fmt.Errorf("psql not found on PATH: install postgresql-client (%w)", err)
	}
	liveConfig, err := pgx.ParseConfig(config.PostgresURL)
	if err != nil {
		return nil, fmt.Errorf("not a PostgreSQL connection URL: %w", err)
	}
	liveConfig.RuntimeParams["timezone"] = "UTC"

	dumpSchema, err := inspectDumpSchema(ctx, pgRestoreBin, dumpPath)
	if err != nil || dumpSchema == "" {
		return nil, errors.Join(ErrDriveRestoreUnreadable, err)
	}
	version, err := driveRestoreDumpVersion(ctx, pgRestoreBin, dumpPath)
	if err != nil {
		return nil, err
	}
	migrations, err := embeddedMigrations()
	if err != nil {
		return nil, err
	}
	latest := migrations[len(migrations)-1].Version
	if version > latest {
		return nil, &DriveRestoreNewerError{DumpVersion: version, BuildVersion: latest}
	}
	upTo := slices.IndexFunc(migrations, func(m migration) bool { return m.Version == version })
	if upTo < 0 {
		return nil, fmt.Errorf("%w: its schema version %d is older than any this build can migrate", ErrDriveRestoreUnreadable, version)
	}

	live := openPostgresPool(*liveConfig)
	defer live.Close()
	info, err := PostgresConnectionInfo(ctx, live)
	if err != nil {
		return nil, err
	}
	var suffix [8]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		return nil, err
	}
	schema := "quark_drive_restore_" + hex.EncodeToString(suffix[:])
	quotedSchema := pgx.Identifier{schema}.Sanitize()
	if _, err := live.ExecContext(ctx, `CREATE SCHEMA `+quotedSchema); err != nil {
		return nil, fmt.Errorf("create the restore staging schema: %w", err)
	}
	stageConfig := liveConfig.Copy()
	// The scratch schema alone: a migration that drops or alters a table must
	// never find the live one behind it.
	stageConfig.RuntimeParams["search_path"] = schema
	stage := &stagedDriveRestore{
		schema: schema, version: version, pool: openPostgresPool(*stageConfig), liveConfig: *liveConfig,
		drop: func() {
			dropPool := openPostgresPool(*liveConfig)
			defer dropPool.Close()
			_, _ = dropPool.ExecContext(context.WithoutCancel(ctx), `DROP SCHEMA IF EXISTS `+quotedSchema+` CASCADE`)
		},
	}
	stage.pool.SetMaxOpenConns(2)
	target := "the restore staging schema"
	if err := runMigrations(ctx, stage.pool, stageConfig.Database, target, migrations[:upTo+1]); err != nil {
		stage.close()
		return nil, err
	}
	if err := loadDriveRestoreRows(ctx, stage.pool, pgRestoreBin, psqlBin, info, dumpPath, dumpSchema, schema, only); err != nil {
		stage.close()
		return nil, err
	}
	if err := runMigrations(ctx, stage.pool, stageConfig.Database, target, migrations); err != nil {
		stage.close()
		return nil, err
	}
	return stage, nil
}

// driveRestoreDumpVersion reads the highest version in the dump's
// quark_migrations rows.
func driveRestoreDumpVersion(ctx context.Context, pgRestoreBin, dumpPath string) (int64, error) {
	var stderr bytes.Buffer
	cmd := exec.CommandContext(ctx, pgRestoreBin, "--data-only", "--table=quark_migrations", "--file=-", dumpPath)
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return 0, err
	}
	if err := cmd.Start(); err != nil {
		return 0, err
	}
	var version int64
	column := -1
	scanner := bufio.NewScanner(stdout)
	for scanner.Scan() {
		line := scanner.Text()
		switch {
		case column < 0:
			_, after, isCopy := strings.Cut(line, "quark_migrations (")
			list, _, closed := strings.Cut(after, ")")
			if !strings.HasPrefix(line, "COPY ") || !isCopy || !closed {
				continue
			}
			column = slices.Index(strings.Split(strings.ReplaceAll(list, " ", ""), ","), "version")
		case line == `\.`:
			column = -1
		default:
			fields := strings.Split(line, "\t")
			if column < len(fields) {
				if v, err := strconv.ParseInt(fields[column], 10, 64); err == nil && v > version {
					version = v
				}
			}
		}
	}
	_, _ = io.Copy(io.Discard, stdout)
	if err := cmd.Wait(); err != nil {
		return 0, fmt.Errorf("%w: %s (%w)", ErrDriveRestoreUnreadable, strings.TrimSpace(stderr.String()), err)
	}
	if version == 0 {
		return 0, fmt.Errorf("%w: it records no schema version", ErrDriveRestoreUnreadable)
	}
	return version, nil
}

// loadDriveRestoreRows streams the dump's rows into the scratch schema
// through psql in one transaction, with the dump's schema name rewritten to
// the scratch one. The tables the migrations seeded are emptied first, and
// every foreign key is checked at commit rather than row by row, because a
// dump lists its tables by name, not by what they reference.
func loadDriveRestoreRows(ctx context.Context, stage *sql.DB, pgRestoreBin, psqlBin string, info PostgresConnInfo, dumpPath, dumpSchema, schema string, only []string) error {
	conn, err := stage.Conn(ctx)
	if err != nil {
		return err
	}
	tables, _, err := postgresTablesAndRefs(ctx, conn)
	if err == nil {
		err = deferForeignKeys(ctx, conn)
	}
	conn.Close()
	if err != nil {
		return err
	}
	if len(only) > 0 {
		tables = slices.DeleteFunc(tables, func(t string) bool { return !slices.Contains(only, t) })
	}
	tables = slices.DeleteFunc(tables, func(t string) bool { return slices.Contains(driveRestoreSkippedTables, t) })
	if len(tables) == 0 {
		return fmt.Errorf("%w: it has none of this Quark's tables", ErrDriveRestoreUnreadable)
	}

	args := []string{"--data-only", "--no-owner", "--no-acl", "--schema=" + dumpSchema}
	quoted := make([]string, len(tables))
	for i, table := range tables {
		args = append(args, "--table="+table)
		quoted[i] = pgx.Identifier{schema, table}.Sanitize()
	}
	args = append(args, "--file=-", dumpPath)
	preamble := "BEGIN;\nTRUNCATE " + strings.Join(quoted, ", ") + " RESTART IDENTITY CASCADE;\n"

	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	pr, pw := io.Pipe()
	streamErr := make(chan error, 1)
	go func() {
		var stderr bytes.Buffer
		restore := exec.CommandContext(ctx, pgRestoreBin, args...)
		restore.Stderr = &stderr
		bw := bufio.NewWriter(pw)
		stdout, err := restore.StdoutPipe()
		if err == nil {
			err = restore.Start()
		}
		if err == nil {
			_, err = bw.WriteString(preamble)
			if err == nil {
				err = rewriteDataOnlySQL(bw, stdout, dumpSchema, schema)
			}
			if err != nil {
				cancel() // pg_restore may be blocked writing to a pipe nobody reads
			}
			if waitErr := restore.Wait(); waitErr != nil && (err == nil || errors.Is(err, io.ErrUnexpectedEOF)) {
				err = fmt.Errorf("%w: %s (%w)", ErrDriveRestoreUnreadable, strings.TrimSpace(stderr.String()), waitErr)
			}
		}
		// No COMMIT after a failure: psql's disconnect rolls everything back.
		if err == nil {
			_, err = bw.WriteString("COMMIT;\n")
		}
		if err == nil {
			err = bw.Flush()
		}
		streamErr <- err
		pw.CloseWithError(err)
	}()

	psql := exec.CommandContext(ctx, psqlBin, appendBundlePGConnArgs([]string{"--quiet", "--set", "ON_ERROR_STOP=1"}, info)...)
	psql.Env = append(os.Environ(), bundlePGEnv(info)...)
	psql.Stdin = pr
	output, err := psql.CombinedOutput()
	pr.CloseWithError(io.ErrClosedPipe) // unblock the writer if psql stopped reading
	if sErr := <-streamErr; sErr != nil && (err == nil || !errors.Is(sErr, io.ErrClosedPipe)) {
		return sErr
	}
	if err != nil {
		return fmt.Errorf("%w: %s (%w)", ErrDriveRestoreUnreadable, strings.TrimSpace(string(output)), err)
	}
	return nil
}

// deferForeignKeys makes every foreign key of conn's schema wait for commit.
func deferForeignKeys(ctx context.Context, conn *sql.Conn) error {
	rows, err := conn.QueryContext(ctx, `
		SELECT c.conrelid::regclass::text, quote_ident(c.conname)
		FROM pg_constraint c JOIN pg_namespace n ON n.oid = c.connamespace
		WHERE c.contype = 'f' AND n.nspname = current_schema()`)
	if err != nil {
		return fmt.Errorf("read the staging foreign keys: %w", err)
	}
	var alters []string
	for rows.Next() {
		var table, constraint string
		if err := rows.Scan(&table, &constraint); err != nil {
			rows.Close()
			return err
		}
		alters = append(alters, fmt.Sprintf(`ALTER TABLE %s ALTER CONSTRAINT %s DEFERRABLE INITIALLY DEFERRED`, table, constraint))
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return fmt.Errorf("read the staging foreign keys: %w", err)
	}
	for _, alter := range alters {
		if _, err := conn.ExecContext(ctx, alter); err != nil {
			return fmt.Errorf("defer a staging foreign key: %w", err)
		}
	}
	return nil
}

// LatestSchemaVersion is the highest migration this build embeds.
func LatestSchemaVersion() (int64, error) {
	migrations, err := embeddedMigrations()
	if err != nil {
		return 0, err
	}
	return migrations[len(migrations)-1].Version, nil
}

package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"regexp"
	"strings"

	"github.com/golang-migrate/migrate/v4/source"
)

// errDirtyLeft is returned by repairDirtySchema when it did not change
// schema_migrations. Startup then refuses, as it does for every other
// database it will not guess at. A probe error rides along so the refusal
// can show why the replay did not decide the question.
var errDirtyLeft = errors.New("dirty schema was not repaired")

type errDirtyUnresolved struct {
	Probe error
}

func (e *errDirtyUnresolved) Error() string {
	if e.Probe == nil {
		return errDirtyLeft.Error()
	}
	return e.Probe.Error()
}

func (e *errDirtyUnresolved) Unwrap() error { return errDirtyLeft }

// dirtyAction is what startup does with a dirty version this build owns.
type dirtyAction int

const (
	// dirtyLeave means the replay did not prove whether the migration landed.
	dirtyLeave dirtyAction = iota
	// dirtyClear means the migration's objects are already there, so the body
	// committed and only the flag is wrong.
	dirtyClear
	// dirtyRewind means the migration is not there, and reapplying it cannot
	// change rows that already exist.
	dirtyRewind
)

// repairDirtySchema undoes the gap in golang-migrate's bookkeeping. The
// driver commits version N with dirty set, runs the migration in a second
// transaction, then clears the flag in a third. A failure of that third
// commit leaves the migration applied and the flag set, and the next start
// refuses it (#3127). The public quark instance hit this on migration 59.
//
// The replay runs in a transaction that is always rolled back, so it cannot
// land the migration a second time. "already exists" or "duplicate column
// name" means the body committed: those are the errors a second run of a
// migration produces, and the body is one transaction, so the rest of it
// committed with the statement that now fails. A clean replay of a migration
// that does not write rows means the body never committed. Anything else,
// including a migration that writes rows and still replays cleanly, is left
// alone: a second run could change data, and the refusal carries the repair.
func repairDirtySchema(sqlDB *sql.DB, migrations source.Driver, version uint) (bool, error) {
	body, err := readMigrationUp(migrations, version)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return false, &errDirtyUnresolved{}
		}
		return false, fmt.Errorf("read migration %d: %w", version, err)
	}
	// 044 rewrites sqlite_master. Replaying it is not a question the probe can
	// answer, and PRAGMA writable_schema is not something to run on a guess.
	if strings.Contains(strings.ToLower(body), "writable_schema") {
		return false, &errDirtyUnresolved{}
	}

	probeErr, err := probeMigration(sqlDB, body)
	if err != nil {
		return false, fmt.Errorf("replay migration %d: %w", version, err)
	}
	switch interpretDirtyProbe(body, probeErr) {
	case dirtyClear:
		if err := setSchemaDirty(sqlDB, false); err != nil {
			return false, err
		}
		slog.Warn("cleared a dirty schema flag; replaying the migration showed it had already been applied",
			"version", version)
		return true, nil
	case dirtyRewind:
		if err := rewindSchema(sqlDB, migrations, version); err != nil {
			return false, err
		}
		slog.Warn("a dirty schema flag marked a migration that had not been applied; it will be applied on this start",
			"version", version)
		return true, nil
	default:
		return false, &errDirtyUnresolved{Probe: probeErr}
	}
}

// refuseDirty is the refusal repairDirtySchema leaves in place. A probe that
// failed for a reason other than "already applied" is attached, so the
// operator sees that error beside the manual steps.
func refuseDirty(database *DatabaseSqlc, state migrationState, migrations source.Driver, unresolved error) error {
	path, err := databaseFilePath(database.Db)
	if err != nil {
		return err
	}
	refusal := refuseToStart(state, path, migrations, nil)
	var left *errDirtyUnresolved
	if errors.As(unresolved, &left) && left.Probe != nil {
		return fmt.Errorf("%w\n\nReplaying migration %d to see whether it had already been applied failed with:\n\n    %v",
			refusal, state.Version, left.Probe)
	}
	return refusal
}

func readMigrationUp(migrations source.Driver, version uint) (string, error) {
	reader, _, err := migrations.ReadUp(version)
	if err != nil {
		return "", err
	}
	defer reader.Close()
	body, err := io.ReadAll(reader)
	if err != nil {
		return "", err
	}
	return string(body), nil
}

// probeMigration runs body and rolls it back. The returned probe error is the
// migration's own error. A non-nil second error means the transaction itself
// failed and the caller must not treat the database as unchanged.
func probeMigration(sqlDB *sql.DB, body string) (probeErr, err error) {
	ctx := context.Background()
	conn, err := sqlDB.Conn(ctx)
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	// IMMEDIATE takes SQLite's write lock up front. PostgreSQL has no such
	// statement; a plain BEGIN is the transaction the replay rolls back.
	begin := `BEGIN IMMEDIATE`
	if BackendOf(sqlDB) == Postgres {
		begin = `BEGIN`
	}
	if _, err := conn.ExecContext(ctx, begin); err != nil {
		return nil, err
	}
	_, probeErr = conn.ExecContext(ctx, body)
	if _, err := conn.ExecContext(ctx, `ROLLBACK`); err != nil {
		return probeErr, err
	}
	return probeErr, nil
}

// rebind turns SQLite's ? placeholders into PostgreSQL's $1, $2, ... The
// statements here are written once, for the engine the pool is open on.
func rebind(sqlDB *sql.DB, query string) string {
	if BackendOf(sqlDB) != Postgres {
		return query
	}
	var rewritten strings.Builder
	n := 1
	for _, r := range query {
		if r != '?' {
			rewritten.WriteRune(r)
			continue
		}
		fmt.Fprintf(&rewritten, "$%d", n)
		n++
	}
	return rewritten.String()
}

func interpretDirtyProbe(body string, probeErr error) dirtyAction {
	if probeErr == nil {
		if migrationWritesRows(body) {
			return dirtyLeave
		}
		return dirtyRewind
	}
	if migrationAlreadyApplied(probeErr) {
		return dirtyClear
	}
	return dirtyLeave
}

func migrationAlreadyApplied(err error) bool {
	message := strings.ToLower(err.Error())
	return strings.Contains(message, "already exists") || strings.Contains(message, "duplicate column name")
}

var (
	migrationDollarQuote  = regexp.MustCompile(`(?s)\$[A-Za-z0-9_]*\$.*?\$[A-Za-z0-9_]*\$`)
	migrationTriggerBody  = regexp.MustCompile(`(?is)CREATE\s+TRIGGER\b.*?END\s*;`)
	migrationLineComment  = regexp.MustCompile(`(?m)--.*$`)
	migrationBlockComment = regexp.MustCompile(`(?s)/\*.*?\*/`)
	migrationString       = regexp.MustCompile(`'(?:[^']|'')*'`)
	migrationRowWrite     = regexp.MustCompile(`\b(?:INSERT|UPDATE|DELETE|REPLACE)\b`)
)

// migrationWritesRows reports whether running the migration changes rows that
// may already be there. A trigger body and a function body do not: they are
// stored, not executed. ON DELETE and ON UPDATE are clauses of a column, not
// statements. CREATE OR REPLACE is a function header.
func migrationWritesRows(body string) bool {
	stripped := migrationLineComment.ReplaceAllString(body, "")
	stripped = migrationBlockComment.ReplaceAllString(stripped, "")
	stripped = migrationDollarQuote.ReplaceAllString(stripped, "")
	stripped = migrationTriggerBody.ReplaceAllString(stripped, "")
	stripped = migrationString.ReplaceAllString(stripped, "''")
	stripped = regexp.MustCompile(`(?i)\bON\s+DELETE\b`).ReplaceAllString(stripped, "")
	stripped = regexp.MustCompile(`(?i)\bON\s+UPDATE\b`).ReplaceAllString(stripped, "")
	stripped = regexp.MustCompile(`(?i)\bOR\s+REPLACE\b`).ReplaceAllString(stripped, "")
	return migrationRowWrite.MatchString(stripped)
}

func setSchemaDirty(sqlDB *sql.DB, dirty bool) error {
	tx, err := sqlDB.Begin()
	if err != nil {
		return fmt.Errorf("clear the dirty schema flag: %w", err)
	}
	defer tx.Rollback()
	result, err := tx.Exec(rebind(sqlDB, `UPDATE schema_migrations SET dirty = ?`), dirty)
	if err != nil {
		return fmt.Errorf("clear the dirty schema flag: %w", err)
	}
	rows, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("clear the dirty schema flag: %w", err)
	}
	if rows != 1 {
		return fmt.Errorf("clear the dirty schema flag: updated %d rows", rows)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("clear the dirty schema flag: %w", err)
	}
	return nil
}

// rewindSchema records the version before the dirty one, with the flag clear,
// so the following migrate run applies the dirty migration and nothing older.
// The first migration has no predecessor: the version row is removed, which
// is the stamp golang-migrate reads as "nothing applied".
func rewindSchema(sqlDB *sql.DB, migrations source.Driver, version uint) error {
	tx, err := sqlDB.Begin()
	if err != nil {
		return fmt.Errorf("rewind the dirty schema flag: %w", err)
	}
	defer tx.Rollback()

	previous, err := migrations.Prev(version)
	if errors.Is(err, fs.ErrNotExist) {
		if _, err := tx.Exec(`DELETE FROM schema_migrations`); err != nil {
			return fmt.Errorf("rewind the dirty schema flag: %w", err)
		}
	} else if err != nil {
		return fmt.Errorf("rewind the dirty schema flag: %w", err)
	} else if _, err := tx.Exec(
		rebind(sqlDB, `UPDATE schema_migrations SET version = ?, dirty = ?`), previous, false,
	); err != nil {
		return fmt.Errorf("rewind the dirty schema flag: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("rewind the dirty schema flag: %w", err)
	}
	return nil
}

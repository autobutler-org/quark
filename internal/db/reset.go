package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
)

// keptTables survive a factory reset: machine-level settings (such as deviceId)
// and the audit log of account request decisions.
var keptTables = []string{"settings", "account_request_history"}

// ResetDatabase resets Quark's PostgreSQL schema in one transaction: every
// object the migrations created is dropped via the down migrations (newest
// first) and recreated via the up migrations, while keptTables' rows and
// identity sequences are preserved.
//
// PostgreSQL's DDL is transactional, so another instance sees either the old
// database or the new one and never a missing table, and a reset that fails
// partway changes nothing. quark_migrations is left alone: the database stays
// at the schema version startup already brought it to, and the up files issue a
// fresh install id.
func ResetDatabase(database *DatabaseSqlc) error {
	if database == nil || database.Db == nil {
		return errors.New("database not initialized")
	}
	ctx := context.Background()
	migs, err := embeddedMigrations()
	if err != nil {
		return fmt.Errorf("failed to load embedded migrations: %w", err)
	}

	tx, err := database.Db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("failed to begin the reset: %w", err)
	}
	// A no-op once Commit has run.
	defer tx.Rollback()

	// Every writer of the apps takes this lock first, so a default apps
	// change cannot commit after the copy of settings below and be lost
	// (#5164).
	if err := New(tx).LockAppGrants(ctx); err != nil {
		return fmt.Errorf("failed to lock app grants: %w", err)
	}

	kept := make([]string, 0, len(keptTables))
	for _, table := range keptTables {
		var exists bool
		if err := tx.QueryRowContext(ctx,
			`SELECT to_regclass(quote_ident(current_schema()) || '.' || quote_ident($1)) IS NOT NULL`, table,
		).Scan(&exists); err != nil {
			return fmt.Errorf("failed to look for %s: %w", table, err)
		}
		if !exists {
			continue
		}
		if _, err := tx.ExecContext(ctx,
			fmt.Sprintf(`CREATE TEMP TABLE "kept_%s" ON COMMIT DROP AS SELECT * FROM "%s"`, table, table),
		); err != nil {
			return fmt.Errorf("failed to set aside %s: %w", table, err)
		}
		kept = append(kept, table)
	}

	for _, m := range slices.Backward(migs) {
		if m.DownSQL == "" {
			continue
		}
		if _, err := tx.ExecContext(ctx, m.DownSQL); err != nil {
			return fmt.Errorf("failed to drop what migration %d made: %w", m.Version, err)
		}
	}
	for _, m := range migs {
		if _, err := tx.ExecContext(ctx, m.UpSQL); err != nil {
			return fmt.Errorf("failed to re-run migration %d: %w", m.Version, err)
		}
	}

	for _, table := range kept {
		if _, err := tx.ExecContext(ctx,
			fmt.Sprintf(`INSERT INTO "%s" SELECT * FROM "kept_%s"`, table, table),
		); err != nil {
			return fmt.Errorf("failed to restore %s: %w", table, err)
		}
		if err := advanceIdentities(ctx, tx, table); err != nil {
			return fmt.Errorf("failed to restore the id sequence of %s: %w", table, err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("failed to commit the reset: %w", err)
	}
	return nil
}

// identityTx is what advanceIdentities runs on: the reset's *sql.Tx, or the
// *sql.Conn MoveToPostgres holds its transaction on.
type identityTx interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
}

// advanceIdentities moves each identity sequence of table past the rows just
// copied into it with their ids. PostgreSQL does not do that for an explicit
// id, and the next insert would otherwise be handed an id a restored row
// holds.
func advanceIdentities(ctx context.Context, tx identityTx, table string) error {
	rows, err := tx.QueryContext(ctx, `
		SELECT column_name FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = $1 AND is_identity = 'YES'`, table)
	if err != nil {
		return err
	}
	columns := []string{}
	for rows.Next() {
		var column string
		if err := rows.Scan(&column); err != nil {
			rows.Close()
			return err
		}
		columns = append(columns, column)
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return err
	}
	for _, column := range columns {
		// With no rows the sequence is set so that the first id is again 1.
		if _, err := tx.ExecContext(ctx, fmt.Sprintf(
			`SELECT setval(pg_get_serial_sequence('%s', '%s'), COALESCE(MAX("%s"), 1), MAX("%s") IS NOT NULL) FROM "%s"`,
			table, column, column, column, table,
		)); err != nil {
			return err
		}
	}
	return nil
}

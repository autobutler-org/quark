package db_test

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// seedDriveRestoreSource makes an old Quark worth restoring: an admin, a second
// account that is turned off, the rows the bundle seed carries, and the job
// and session a restore must leave behind.
func seedDriveRestoreSource(t *testing.T, sqlDB *sql.DB) {
	t.Helper()
	stmts := append([]string{}, bundleSeed...)
	stmts = append(stmts,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin, status)
			VALUES (9, 'bob', 'p', 'r', 1, 'disabled')`,
		`INSERT INTO settings (key, value) VALUES ('authSaltSecret', '"00ff"')
			ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`,
		`INSERT INTO jobs (kind, name, params, status) VALUES ('snapshot-backup', 'Back up', '{}', 'running')`,
	)
	for _, stmt := range stmts {
		if _, err := sqlDB.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
}

func driveRestoreDump(t *testing.T, sourceURL string) string {
	t.Helper()
	dump := filepath.Join(t.TempDir(), "postgres_backup.dump")
	if err := db.DumpForTest(context.Background(), sourceURL, dump); err != nil {
		t.Fatal(err)
	}
	return dump
}

func countRows(t *testing.T, sqlDB *sql.DB, table string) int64 {
	t.Helper()
	var n int64
	if err := sqlDB.QueryRow(`SELECT COUNT(*) FROM ` + table).Scan(&n); err != nil {
		t.Fatalf("count %s: %v", table, err)
	}
	return n
}

// Not parallel: it looks for staging schemas in the whole database, where
// another test's restore would leave one for a moment.
func TestDriveRestore_InspectsAndAppliesADump(t *testing.T) {
	ctx := context.Background()
	sourceURL, targetURL := dbtest.PostgresURL(t), dbtest.PostgresURL(t)
	source := connectToPostgres(t, sourceURL)
	seedDriveRestoreSource(t, source.Db)
	want := bundleRows(t, source.Db)
	want = want[:len(want)-1] + "0" // file_content is rebuilt, not restored
	dump := driveRestoreDump(t, sourceURL)

	target := connectToPostgres(t, targetURL)
	config := db.Config{PostgresURL: targetURL}
	info, err := db.InspectDriveRestoreDump(ctx, config, dump)
	if err != nil {
		t.Fatalf("InspectDriveRestoreDump: %v", err)
	}
	if info.Accounts != 2 || len(info.Admins) != 1 || info.Admins[0] != "ada" || info.AuthSaltSecret != `"00ff"` {
		t.Errorf("inspected %+v, want 2 accounts, the active admin ada and the dump's salt secret", info)
	}
	if got := countRows(t, target.Db, "users"); got != 0 {
		t.Fatalf("inspecting left %d accounts on the target", got)
	}

	// A finish that fails leaves the target as it was.
	boom := errors.New("boom")
	err = db.ApplyDriveRestoreDump(ctx, config, dump, func(context.Context, *sql.Tx) error { return boom })
	if !errors.Is(err, boom) || countRows(t, target.Db, "users") != 0 {
		t.Fatalf("a failed finish = %v with %d accounts, want boom and none", err, countRows(t, target.Db, "users"))
	}

	finished := false
	err = db.ApplyDriveRestoreDump(ctx, config, dump, func(ctx context.Context, tx *sql.Tx) error {
		finished = true
		_, err := tx.ExecContext(ctx, `INSERT INTO settings (key, value) VALUES ('marker', '1')`)
		return err
	})
	if err != nil || !finished {
		t.Fatalf("ApplyDriveRestoreDump = %v, finish ran %v", err, finished)
	}
	if got := bundleRows(t, target.Db); got != want {
		t.Errorf("restored rows = %q, want %q", got, want)
	}
	for _, table := range []string{"jobs", "sessions", "file_content"} {
		if got := countRows(t, target.Db, table); got != 0 {
			t.Errorf("%s has %d rows after a restore, want none", table, got)
		}
	}
	if got := countRows(t, target.Db, "settings WHERE key = 'marker'"); got != 1 {
		t.Errorf("finish's row was not committed with the restore")
	}
	// A new account takes an id past the restored ones.
	var id int64
	if err := target.Db.QueryRow(`INSERT INTO users (username, password_hash, recovery_phrase_hash)
		VALUES ('cy', 'p', 'r') RETURNING id`).Scan(&id); err != nil || id <= 9 {
		t.Errorf("next account id = %d, %v; want one past 9", id, err)
	}
	var schemas int64
	if err := target.Db.QueryRow(`SELECT COUNT(*) FROM pg_namespace WHERE nspname LIKE 'quark\_drive\_restore\_%'`).Scan(&schemas); err != nil || schemas != 0 {
		t.Errorf("%d staging schemas left behind, %v", schemas, err)
	}

	// The Quark has accounts now: a second restore is refused.
	if err := db.ApplyDriveRestoreDump(ctx, config, dump, nil); !errors.Is(err, db.ErrDriveRestoreAccountsExist) {
		t.Errorf("a restore onto a set-up Quark = %v, want ErrDriveRestoreAccountsExist", err)
	}
}

func TestDriveRestore_RefusesADumpFromANewerQuark(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	sourceURL, targetURL := dbtest.PostgresURL(t), dbtest.PostgresURL(t)
	source := connectToPostgres(t, sourceURL)
	seedDriveRestoreSource(t, source.Db)
	if _, err := source.Db.Exec(`INSERT INTO quark_migrations (version) VALUES (99999)`); err != nil {
		t.Fatal(err)
	}
	dump := driveRestoreDump(t, sourceURL)
	target := connectToPostgres(t, targetURL)

	var newer *db.DriveRestoreNewerError
	_, err := db.InspectDriveRestoreDump(ctx, db.Config{PostgresURL: targetURL}, dump)
	if !errors.As(err, &newer) || newer.DumpVersion != 99999 {
		t.Fatalf("InspectDriveRestoreDump = %v, want a DriveRestoreNewerError at 99999", err)
	}
	err = db.ApplyDriveRestoreDump(ctx, db.Config{PostgresURL: targetURL}, dump, nil)
	if !errors.As(err, &newer) || countRows(t, target.Db, "users") != 0 {
		t.Fatalf("ApplyDriveRestoreDump = %v, want a refusal that restores nothing", err)
	}
}

func TestDriveRestore_MigratesAnOlderDumpForward(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	sourceURL, targetURL := dbtest.PostgresURL(t), dbtest.PostgresURL(t)
	older, err := db.MigrateBelowLatestForTest(ctx, sourceURL, 3)
	if err != nil {
		t.Fatal(err)
	}
	source, err := sql.Open("pgx", sourceURL)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	if _, err := source.Exec(`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin)
		VALUES (7, 'ada', 'p', 'r', 1)`); err != nil {
		t.Fatal(err)
	}
	dump := driveRestoreDump(t, sourceURL)

	target := connectToPostgres(t, targetURL)
	config := db.Config{PostgresURL: targetURL}
	info, err := db.InspectDriveRestoreDump(ctx, config, dump)
	if err != nil || info.SchemaVersion != older {
		t.Fatalf("InspectDriveRestoreDump = %+v, %v; want schema version %d", info, err, older)
	}
	if err := db.ApplyDriveRestoreDump(ctx, config, dump, nil); err != nil {
		t.Fatalf("ApplyDriveRestoreDump: %v", err)
	}
	var username string
	if err := target.Db.QueryRow(`SELECT username FROM users WHERE id = 7`).Scan(&username); err != nil || username != "ada" {
		t.Errorf("restored account = %q, %v", username, err)
	}
	// The live schema stays at this build's version.
	var live, latest int64
	if err := target.Db.QueryRow(`SELECT MAX(version) FROM quark_migrations`).Scan(&live); err != nil {
		t.Fatal(err)
	}
	if latest, err = db.MigrateBelowLatestForTest(ctx, dbtest.PostgresURL(t), 0); err != nil || live != latest {
		t.Errorf("live schema version = %d, want %d (%v)", live, latest, err)
	}
}

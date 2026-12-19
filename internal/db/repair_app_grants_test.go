package db_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// movedInstall returns the URL of a migrated PostgreSQL schema holding two
// accounts and, when receipt is non-nil, that migration receipt.
func movedInstall(t *testing.T, receipt *db.SQLiteMigrationReceipt, seed ...string) string {
	t.Helper()
	databaseURL := dbtest.PostgresURL(t)
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { pg.Db.Close() })
	stmts := append([]string{
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin) VALUES (1, 'ada', 'p', 'r', 1)`,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (2, 'eve', 'p', 'r')`,
	}, seed...)
	for _, stmt := range stmts {
		if _, err := pg.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	if receipt != nil {
		encoded, err := json.Marshal(receipt)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := pg.Db.Exec(`INSERT INTO settings (key, value) VALUES ($1, $2)`,
			db.SQLiteMigrationReceiptSettingKey, string(encoded)); err != nil {
			t.Fatal(err)
		}
	}
	return databaseURL
}

func receiptWith(grants db.MovedTableReceipt) *db.SQLiteMigrationReceipt {
	grants.Table = "user_app_grants"
	return &db.SQLiteMigrationReceipt{Version: 1, SourceFingerprint: "abc", Tables: []db.MovedTableReceipt{grants}}
}

func countGrants(t *testing.T, databaseURL string) int64 {
	t.Helper()
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	defer pg.Db.Close()
	var n int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM user_app_grants`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func countCustomized(t *testing.T, databaseURL string) int64 {
	t.Helper()
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	defer pg.Db.Close()
	var n int64
	if err := pg.Db.QueryRow(`SELECT COUNT(*) FROM users WHERE apps_customized`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// TestRepairSkippedAppGrants_GrantsEveryAppWhenSkippedAndEmpty covers an
// install that moved before #5123: its receipt lists user_app_grants as
// skipped and no account holds a grant (#5127).
func TestRepairSkippedAppGrants_GrantsEveryAppWhenSkippedAndEmpty(t *testing.T) {
	// Migration 104 marks an account holding no app customized (#5132).
	// A pending request is granted nothing: approval gives it its apps (#5163).
	databaseURL := movedInstall(t, receiptWith(db.MovedTableReceipt{Skipped: true}),
		`UPDATE users SET apps_customized = TRUE`,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, status) VALUES (3, 'pat', 'p', 'r', 'pending')`)

	granted, err := db.RepairSkippedAppGrants(context.Background(), databaseURL)
	if err != nil {
		t.Fatalf("RepairSkippedAppGrants: %v", err)
	}
	want := int64(2 * len(db.AppsGrantedOnUpgrade))
	if granted != want || countGrants(t, databaseURL) != want {
		t.Errorf("granted = %d, rows = %d; want %d", granted, countGrants(t, databaseURL), want)
	}

	// Every app is the default until one is set: every account follows it.
	if n := countCustomized(t, databaseURL); n != 0 {
		t.Errorf("customized accounts = %d, want 0", n)
	}

	// Once grants exist the condition is false, so a second start does nothing.
	again, err := db.RepairSkippedAppGrants(context.Background(), databaseURL)
	if err != nil || again != 0 {
		t.Errorf("second run = %d, %v; want 0, nil", again, err)
	}
}

func TestRepairSkippedAppGrants_LeavesInstallsAlone(t *testing.T) {
	cases := map[string]struct {
		receipt *db.SQLiteMigrationReceipt
		seed    []string
		want    int64
	}{
		"a grant exists": {
			receipt: receiptWith(db.MovedTableReceipt{Skipped: true}),
			seed:    []string{`INSERT INTO user_app_grants (user_id, app_id) VALUES (2, 'files')`},
			want:    1,
		},
		"the default apps are set": {
			receipt: receiptWith(db.MovedTableReceipt{Skipped: true}),
			seed:    []string{`INSERT INTO settings (key, value) VALUES ('default_apps', '[]')`},
		},
		"no receipt":                  {},
		"receipt lists it copied":     {receipt: receiptWith(db.MovedTableReceipt{Checksum: "abc"})},
		"receipt lists it backfilled": {receipt: receiptWith(db.MovedTableReceipt{Backfilled: true})},
		"receipt does not list it":    {receipt: &db.SQLiteMigrationReceipt{Version: 1, SourceFingerprint: "abc"}},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			databaseURL := movedInstall(t, tc.receipt, tc.seed...)
			granted, err := db.RepairSkippedAppGrants(context.Background(), databaseURL)
			if err != nil {
				t.Fatalf("RepairSkippedAppGrants: %v", err)
			}
			if got := countGrants(t, databaseURL); granted != 0 || got != tc.want {
				t.Errorf("granted = %d, rows = %d; want 0, %d", granted, got, tc.want)
			}
		})
	}
}

// TestRepairSkippedAppGrants_EmptyDatabase is a fresh install's first start:
// serve calls the repair before the migrations have created any table.
func TestRepairSkippedAppGrants_EmptyDatabase(t *testing.T) {
	granted, err := db.RepairSkippedAppGrants(context.Background(), dbtest.PostgresURL(t))
	if err != nil || granted != 0 {
		t.Errorf("RepairSkippedAppGrants = %d, %v; want 0, nil", granted, err)
	}
}

// TestRepairSkippedAppGrants_BeforeMigration104 is the first start after
// upgrading an install still stuck from the move: serve runs the repair before
// the migrations, so the schema has no users.apps_customized yet (#5132). The
// repair grants every app, and migration 104 then has every account follow
// the default, which is every app.
func TestRepairSkippedAppGrants_BeforeMigration104(t *testing.T) {
	databaseURL := movedInstall(t, receiptWith(db.MovedTableReceipt{Skipped: true}))
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	for _, stmt := range []string{
		`ALTER TABLE users DROP COLUMN apps_customized`,
		`DELETE FROM quark_migrations WHERE version >= 104`,
	} {
		if _, err := pg.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	pg.Db.Close()

	granted, err := db.RepairSkippedAppGrants(context.Background(), databaseURL)
	if err != nil {
		t.Fatalf("RepairSkippedAppGrants: %v", err)
	}
	if want := int64(2 * len(db.AppsGrantedOnUpgrade)); granted != want {
		t.Errorf("granted = %d, want %d", granted, want)
	}

	// Connecting migrates, running 104 over the repaired grants.
	if n := countCustomized(t, databaseURL); n != 0 {
		t.Errorf("customized accounts after migration 104 = %d, want 0", n)
	}
}

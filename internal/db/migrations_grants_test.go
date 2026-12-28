package db_test

import (
	"context"
	"encoding/json"
	"os"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// TestMigration126_UpgradeKeepsEveryMenu runs migration 126 over accounts, a
// stored default and invitations as an upgrade finds them (#5325): each gains
// exactly the apps it already saw through its other grants.
func TestMigration126_UpgradeKeepsEveryMenu(t *testing.T) {
	t.Parallel()
	want := map[string][]string{
		`["files"]`:          {"feeds", "files", "music", "videos"},
		`["photos"]`:         {"feeds", "photos", "videos"},
		`["chat", "vault"]`:  {"chat", "feeds", "vault"},
		`[]`:                 {},
		`["files", "music"]`: {"feeds", "files", "music", "videos"},
	}
	for apps, wantApps := range want {
		t.Run(apps, func(t *testing.T) {
			database := dbtest.NewDB(t)
			exec := func(query string, args ...any) {
				t.Helper()
				if _, err := database.Db.Exec(query, args...); err != nil {
					t.Fatalf("%s: %v", query, err)
				}
			}
			run := func(file string) {
				t.Helper()
				body, err := os.ReadFile("migrations/" + file)
				if err != nil {
					t.Fatal(err)
				}
				exec(string(body))
			}
			check := func(when, query string, want []string) {
				t.Helper()
				var raw string
				if err := database.Db.QueryRow(query).Scan(&raw); err != nil {
					t.Fatalf("%s: %v", query, err)
				}
				var got []string
				if err := json.Unmarshal([]byte(raw), &got); err != nil {
					t.Fatal(err)
				}
				slices.Sort(got)
				if got = slices.Compact(got); !slices.Equal(got, want) {
					t.Errorf("%s: %s = %v, want %v", when, query, got, want)
				}
			}
			run("126_grant_music_videos_feeds.down.sql")
			exec(`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'u', 'p', 'r')`)
			exec(`INSERT INTO user_app_grants (user_id, app_id) SELECT 1, jsonb_array_elements_text($1::TEXT::JSONB)`, apps)
			exec(`INSERT INTO settings (key, value) VALUES ('default_apps', $1)`, apps)
			exec(`INSERT INTO user_invitations (code_hash, username, created_by, apps, expires_at) VALUES ('a', 'x', 1, $1, NOW()), ('b', 'y', 1, NULL, NOW())`, apps)

			sources := []string{
				`SELECT COALESCE(jsonb_agg(app_id), '[]')::TEXT FROM user_app_grants`,
				`SELECT value FROM settings WHERE key = 'default_apps'`,
				`SELECT apps FROM user_invitations WHERE code_hash = 'a'`,
			}
			run("126_grant_music_videos_feeds.up.sql")
			for _, source := range sources {
				check("up", source, wantApps)
			}
			var untouched bool
			if err := database.Db.QueryRow(`SELECT apps IS NULL FROM user_invitations WHERE code_hash = 'b'`).Scan(&untouched); err != nil || !untouched {
				t.Errorf("an invitation following the default was given its own apps (%v)", err)
			}

			run("126_grant_music_videos_feeds.down.sql")
			before := slices.DeleteFunc(slices.Clone(wantApps), func(app string) bool {
				return app == "music" || app == "videos" || app == "feeds"
			})
			for _, source := range sources {
				check("down", source, before)
			}
		})
	}
}

// TestMigration104_UpgradeKeepsEveryAccountsApps runs migration 104 over
// accounts as an upgrade finds them (#5132): one holding every app follows
// the default, and the others, with fewer or none, keep their own grants.
func TestMigration104_UpgradeKeepsEveryAccountsApps(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	run := func(file string) {
		t.Helper()
		body, err := os.ReadFile("migrations/" + file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := database.Db.Exec(string(body)); err != nil {
			t.Fatalf("%s: %v", file, err)
		}
	}
	run("104_user_apps_customized.down.sql")
	for _, stmt := range []string{
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'all', 'p', 'r'), (2, 'some', 'p', 'r'), (3, 'none', 'p', 'r')`,
		`INSERT INTO user_app_grants (user_id, app_id)
			SELECT 1, a FROM unnest(ARRAY['files', 'photos', 'calendar', 'docs', 'sheets', 'slides', 'books', 'chat', 'vault']) AS a`,
		`INSERT INTO user_app_grants (user_id, app_id) VALUES (2, 'files'), (2, 'chat')`,
	} {
		if _, err := database.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	run("104_user_apps_customized.up.sql")

	want := map[string]bool{"all": false, "some": true, "none": true}
	for username, customized := range want {
		var got bool
		if err := database.Db.QueryRow(`SELECT apps_customized FROM users WHERE username = $1`, username).Scan(&got); err != nil {
			t.Fatal(err)
		}
		if got != customized {
			t.Errorf("%s apps_customized = %v, want %v", username, got, customized)
		}
	}
	var grants int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM user_app_grants`).Scan(&grants); err != nil || grants != 11 {
		t.Errorf("grants = %d, %v; want 11, untouched", grants, err)
	}
}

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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
	databaseURL := movedInstall(t, receiptWith(db.MovedTableReceipt{Skipped: true}))
	pg, err := db.ConnectToPostgres(databaseURL)
	if err != nil {
		t.Fatal(err)
	}
	for _, stmt := range []string{
		`ALTER TABLE users DROP COLUMN apps_customized`,
		`DELETE FROM quark_migrations WHERE version = 104`,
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

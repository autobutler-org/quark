package db_test

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// bundleSeed is a little of everything a bundle must carry: accounts, a
// self-referencing album, a blob, a flag, and derived content-search text.
var bundleSeed = []string{
	`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin, created_at)
		VALUES (7, 'ada', 'p', 'r', 1, '2026-01-02 03:04:05+00')`,
	`INSERT INTO sessions (token, user_id, expires_at) VALUES ('t1', 7, '2026-12-31 23:59:59+00')`,
	`INSERT INTO photo_albums (id, name, user_id) VALUES (5, 'trips', 7)`,
	`INSERT INTO photo_albums (id, name, parent_id, user_id) VALUES (3, 'paris', 5, 7)`,
	`INSERT INTO vault_keys (user_id, wrapped_by_password, salt_pw, wrapped_by_phrase, salt_rp, kdf_params)
		VALUES (7, '\x00ff10'::bytea, '\x01'::bytea, ''::bytea, '\x01'::bytea, '{}')`,
	`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked) VALUES ('', 'a.jpg', true)`,
	`INSERT INTO group_members (group_id, user_id) SELECT id, 7 FROM groups WHERE name = 'everyone'`,
	`INSERT INTO file_content (serial, rel_path, extracted) VALUES ('', 'a.txt', 'hello')`,
}

func bundleRows(t *testing.T, sqlDB *sql.DB) string {
	t.Helper()
	var username, wrapped, empty, installID string
	var isAdmin, albums, content int64
	var parent sql.NullInt64
	queries := []struct {
		query string
		dest  []any
	}{
		{`SELECT username, is_admin FROM users WHERE id = 7`, []any{&username, &isAdmin}},
		{`SELECT encode(wrapped_by_password, 'hex'), encode(wrapped_by_phrase, 'hex') FROM vault_keys WHERE user_id = 7`, []any{&wrapped, &empty}},
		{`SELECT COUNT(*) FROM photo_albums`, []any{&albums}},
		{`SELECT parent_id FROM photo_albums WHERE id = 3`, []any{&parent}},
		{`SELECT COUNT(*) FROM file_content`, []any{&content}},
		{`SELECT install_id FROM install`, []any{&installID}},
	}
	for _, q := range queries {
		if err := sqlDB.QueryRow(q.query).Scan(q.dest...); err != nil {
			t.Fatalf("%s: %v", q.query, err)
		}
	}
	return fmt.Sprint(username, strings.ToLower(wrapped), "["+empty+"]", installID, isAdmin, albums, parent.Int64, content)
}

func exportBundle(t *testing.T, params db.ExportDatabaseParams) string {
	t.Helper()
	params.Dest = filepath.Join(t.TempDir(), "bundle.dump")
	if _, err := db.ExportDatabase(context.Background(), params); err != nil {
		t.Fatalf("ExportDatabase: %v", err)
	}
	return params.Dest
}

func TestBundle_PostgresToPostgres(t *testing.T) {
	t.Parallel()
	firstURL := dbtest.PostgresURL(t)
	secondURL := dbtest.PostgresURL(t)
	ctx := context.Background()

	firstDB := connectToPostgres(t, firstURL)
	for _, stmt := range bundleSeed {
		if _, err := firstDB.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	want := bundleRows(t, firstDB.Db)
	// file_content is rebuilt on startup, not copied.
	want = want[:len(want)-1] + "0"

	dump := exportBundle(t, db.ExportDatabaseParams{Source: db.Config{PostgresURL: firstURL}})

	targetCfg := db.Config{PostgresURL: secondURL}
	params := db.ImportDatabaseParams{BundleDB: dump, Target: targetCfg}
	result, err := db.ImportDatabase(ctx, params)
	if err != nil {
		t.Fatalf("ImportDatabase: %v", err)
	}
	counts := map[string]int64{}
	for _, table := range result.Tables {
		counts[table.Table] = table.Rows
	}
	if counts["users"] != 1 || counts["photo_albums"] != 2 || counts["install"] != 1 || counts["groups"] != 1 {
		t.Errorf("imported counts = %v", counts)
	}

	secondDB := connectToPostgres(t, secondURL)
	if got := bundleRows(t, secondDB.Db); got != want {
		t.Errorf("rows on target PostgreSQL = %q, want %q", got, want)
	}

	// The target install is in use now: a second import is refused and changes nothing.
	if _, err := db.ImportDatabase(ctx, params); err == nil || !strings.Contains(err.Error(), "already has 1 account") {
		t.Fatalf("second ImportDatabase = %v, want a refusal", err)
	}
}

// A cross-schema import that fails after rows have reached the target rolls
// everything back, whichever end of the stream failed (#5144).
func TestBundle_FailedImportLeavesTheTargetUnchanged(t *testing.T) {
	t.Parallel()
	sourceURL := dbtest.PostgresURL(t)
	source := connectToPostgres(t, sourceURL)
	for _, stmt := range append([]string{
		`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked)
			SELECT '', md5(n::text) || md5((-n)::text), true FROM generate_series(1, 50000) n`,
	}, bundleSeed...) {
		if _, err := source.Db.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}
	dump := exportBundle(t, db.ExportDatabaseParams{Source: db.Config{PostgresURL: sourceURL}})

	for _, tc := range []struct {
		name    string
		prepare func(t *testing.T, target *sql.DB, dump string)
		wantErr string
	}{
		{"pg_restore fails on a truncated dump", func(t *testing.T, _ *sql.DB, dump string) {
			stat, err := os.Stat(dump)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.Truncate(dump, stat.Size()/2); err != nil {
				t.Fatal(err)
			}
		}, "pg_restore data export failed"},
		{"psql fails on a rejected row", func(t *testing.T, target *sql.DB, _ string) {
			if _, err := target.Exec(`ALTER TABLE photo_hashes ADD CONSTRAINT no_a CHECK (rel_path <> 'a.jpg')`); err != nil {
				t.Fatal(err)
			}
		}, "psql restore failed"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			targetURL := dbtest.PostgresURL(t)
			target := connectToPostgres(t, targetURL)
			if _, err := target.Db.Exec(`INSERT INTO photo_hashes (device_serial, rel_path, taken_checked) VALUES ('', 'before.jpg', true)`); err != nil {
				t.Fatal(err)
			}
			contents, err := os.ReadFile(dump)
			if err != nil {
				t.Fatal(err)
			}
			bundle := filepath.Join(t.TempDir(), "bundle.dump")
			if err := os.WriteFile(bundle, contents, 0o600); err != nil {
				t.Fatal(err)
			}
			tc.prepare(t, target.Db, bundle)

			_, err = db.ImportDatabase(context.Background(), db.ImportDatabaseParams{
				BundleDB: bundle,
				Target:   db.Config{PostgresURL: targetURL},
			})
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("ImportDatabase = %v, want %q", err, tc.wantErr)
			}
			var hashes, users int64
			var path string
			if err := target.Db.QueryRow(`SELECT COUNT(*), MIN(rel_path), (SELECT COUNT(*) FROM users) FROM photo_hashes`).Scan(&hashes, &path, &users); err != nil {
				t.Fatal(err)
			}
			if hashes != 1 || path != "before.jpg" || users != 0 {
				t.Errorf("target has %d hashes (first %q) and %d users, want only before.jpg", hashes, path, users)
			}
		})
	}
}

func TestBundle_ExportRefusesAnOlderSchema(t *testing.T) {
	t.Parallel()
	databaseURL := dbtest.PostgresURL(t)
	database := connectToPostgres(t, databaseURL)
	if _, err := database.Db.Exec(`DELETE FROM quark_migrations WHERE version = (SELECT MAX(version) FROM quark_migrations)`); err != nil {
		t.Fatal(err)
	}
	_, err := db.ExportDatabase(context.Background(), db.ExportDatabaseParams{
		Source: db.Config{PostgresURL: databaseURL},
		Dest:   filepath.Join(t.TempDir(), "b.dump"),
	})
	if err == nil || !strings.Contains(err.Error(), "Start this build of Quark once") {
		t.Fatalf("ExportDatabase on an older schema = %v, want a refusal", err)
	}
}

func TestBundle_ImportsLegacySQLiteBundle(t *testing.T) {
	t.Parallel()
	targetURL := dbtest.PostgresURL(t)
	legacyBundle := sqliteFileForMove(t,
		`INSERT INTO users (id, username, password_hash, recovery_phrase_hash, is_admin, created_at)
			VALUES (7, 'ada', 'p', 'r', 1, '2026-01-02 03:04:05')`,
		`INSERT INTO photo_albums (id, name, user_id) VALUES (5, 'trips', 7)`,
	)
	result, err := db.ImportDatabase(context.Background(), db.ImportDatabaseParams{
		BundleDB: legacyBundle,
		Target:   db.Config{PostgresURL: targetURL},
	})
	if err != nil {
		t.Fatalf("ImportDatabase from legacy SQLite bundle: %v", err)
	}
	counts := map[string]int64{}
	for _, table := range result.Tables {
		counts[table.Table] = table.Rows
	}
	if counts["users"] != 1 || counts["photo_albums"] != 1 {
		t.Errorf("imported legacy counts = %v", counts)
	}
}

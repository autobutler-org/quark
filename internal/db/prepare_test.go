package db_test

import (
	"database/sql"
	"encoding/hex"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// Preparing every generated statement against a real migrated PostgreSQL schema
// proves PostgreSQL accepts every query's syntax, types, and functions.
func TestEveryGeneratedQueryPrepares(t *testing.T) {
	t.Parallel()
	files, err := filepath.Glob("*.sql.go")
	if err != nil || len(files) == 0 {
		t.Fatalf("no generated query files found: %v", err)
	}
	database := dbtest.NewDB(t)
	total := 0
	for _, file := range files {
		source, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		checked, failures := dbtest.PrepareAll(database.Db, string(source))
		total += checked
		for _, failure := range failures {
			t.Errorf("%s: %s", file, failure)
		}
	}
	if total == 0 {
		t.Fatal("found no statements in the generated files; the generatedQuery pattern no longer matches sqlc's output")
	}
	t.Logf("prepared %d statements", total)
}

// The check above is only worth having if it can fail on statements PostgreSQL rejects.
func TestPrepareAllReportsARejectedStatement(t *testing.T) {
	t.Parallel()
	source := "const good = `-- name: Good :one\nSELECT install_id FROM install WHERE id = $1\n`\n" +
		"const mistyped = `-- name: Mistyped :many\nSELECT id FROM jobs WHERE status = 1\n`\n" +
		"const noColumn = `-- name: NoColumn :one\nSELECT no_such_column FROM install\n`\n"
	checked, failures := dbtest.PrepareAll(dbtest.NewDB(t).Db, source)
	if checked != 3 || len(failures) != 2 {
		t.Fatalf("checked %d statements with failures %q, want 3 checked and Mistyped and NoColumn rejected", checked, failures)
	}
}

func TestNewInstallID(t *testing.T) {
	t.Parallel()
	first, second := db.NewInstallID(), db.NewInstallID()
	if raw, err := hex.DecodeString(first); err != nil || len(raw) != 16 || first == second {
		t.Fatalf("NewInstallID() = %q then %q, want two different ids of 32 hex digits", first, second)
	}
}

// The down migrations leave nothing behind, and the schema comes back after.
func TestPostgresMigrationsRunDownAndUpAgain(t *testing.T) {
	t.Parallel()
	conn, err := sql.Open("pgx", dbtest.PostgresURL(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })

	runDir := func(direction string) {
		t.Helper()
		files, err := filepath.Glob(filepath.Join("migrations", "*."+direction+".sql"))
		if err != nil || len(files) == 0 {
			t.Fatalf("no %s migrations found: %v", direction, err)
		}
		sort.Strings(files)
		if direction == "down" {
			sort.Sort(sort.Reverse(sort.StringSlice(files)))
		}
		for _, file := range files {
			body, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := conn.Exec(string(body)); err != nil {
				t.Fatalf("apply %s: %v", file, err)
			}
		}
	}

	runDir("up")
	runDir("down")
	var left int
	if err := conn.QueryRow(`SELECT
		(SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = current_schema())
		+ (SELECT COUNT(*) FROM information_schema.routines WHERE routine_schema = current_schema())`).Scan(&left); err != nil {
		t.Fatal(err)
	}
	if left != 0 {
		t.Errorf("the down migrations left %d tables and functions behind", left)
	}
	runDir("up")
}

// TestPostgresSearchIndexesPresent verifies that migrations install the GIN
// indexes backing music search (066_music_search) and trigram filename search
// (067_file_index_trgm).
func TestPostgresSearchIndexesPresent(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	for _, index := range []string{"idx_music_tracks_search_vector", "idx_file_index_search_name_trgm"} {
		var count int
		if err := database.Db.QueryRow(
			`SELECT COUNT(*) FROM pg_indexes WHERE schemaname = current_schema() AND indexname = $1`, index,
		).Scan(&count); err != nil {
			t.Fatalf("inspect index %s: %v", index, err)
		}
		if count != 1 {
			t.Errorf("PostgreSQL index %s missing (count=%d)", index, count)
		}
	}
}

// The SQL helper functions defined in migrations: forms the queries use and
// refusals for unsupported forms.
func TestSQLHelperFunctions(t *testing.T) {
	t.Parallel()
	conn := dbtest.NewDB(t).Db

	var ago, now time.Time
	if err := conn.QueryRow(`SELECT datetime('now', '-' || CAST($1 AS BIGINT) || ' seconds'), CURRENT_TIMESTAMP`, 90).Scan(&ago, &now); err != nil {
		t.Fatalf("datetime('now', '-90 seconds'): %v", err)
	}
	if got := now.Sub(ago); got != 90*time.Second {
		t.Errorf("datetime('now', '-90 seconds') is %v before CURRENT_TIMESTAMP, want 1m30s", got)
	}
	if err := conn.QueryRow(`SELECT datetime('2026-01-01 00:00:00', '-90 seconds')`).Scan(&ago); err == nil {
		t.Error("datetime() accepted a base other than 'now'")
	}

	var stamped time.Time
	if err := conn.QueryRow(`SELECT strftime('%Y-%m-%d %H:%M:%f', 'now'), CURRENT_TIMESTAMP`).Scan(&stamped, &now); err != nil {
		t.Fatalf("strftime('%%Y-%%m-%%d %%H:%%M:%%f', 'now'): %v", err)
	}
	if !stamped.Equal(now) {
		t.Errorf("strftime('%%Y-%%m-%%d %%H:%%M:%%f', 'now') = %v, want CURRENT_TIMESTAMP %v", stamped, now)
	}
	if err := conn.QueryRow(`SELECT strftime('%Y-%m-%d', 'now')`).Scan(&stamped); err == nil {
		t.Error("strftime() accepted a format other than milliseconds")
	}

	for _, tc := range []struct {
		doc, path string
		want      sql.NullString
	}{
		{`{"targetDeviceSerial":"abc"}`, "$.targetDeviceSerial", sql.NullString{String: "abc", Valid: true}},
		{`{"a":{"b":5}}`, "$.a.b", sql.NullString{String: "5", Valid: true}},
		{`{"a":1}`, "$.missing", sql.NullString{}},
		{`{"a":null}`, "$.a", sql.NullString{}},
	} {
		var got sql.NullString
		if err := conn.QueryRow(`SELECT json_extract($1, $2)`, tc.doc, tc.path).Scan(&got); err != nil {
			t.Fatalf("json_extract(%s, %s): %v", tc.doc, tc.path, err)
		}
		if got != tc.want {
			t.Errorf("json_extract(%s, %s) = %+v, want %+v", tc.doc, tc.path, got, tc.want)
		}
	}

	for _, tc := range []struct {
		haystack, needle string
		want             int64
	}{
		{"photos 2024", "2024", 8},
		{"photos 2024", "", 1},
		{"日本語.txt", ".txt", 4},
		{"a%b_c", "%b_", 2},
		{"abc", "x", 0},
	} {
		var got int64
		if err := conn.QueryRow(`SELECT instr($1, $2)`, tc.haystack, tc.needle).Scan(&got); err != nil {
			t.Fatalf("instr(%q, %q): %v", tc.haystack, tc.needle, err)
		}
		if got != tc.want {
			t.Errorf("instr(%q, %q) = %d, want %d", tc.haystack, tc.needle, got, tc.want)
		}
	}
}

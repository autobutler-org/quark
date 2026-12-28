package db

import (
	"bytes"
	"context"
	"database/sql"
	"math"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestConvertForPostgres(t *testing.T) {
	t.Parallel()
	at := time.Date(2026, 8, 28, 16, 4, 23, 0, time.UTC)
	atMicro := time.Date(2026, 8, 28, 16, 4, 23, 123456000, time.UTC)
	for _, tc := range []struct {
		name     string
		value    any
		dataType string
		want     any
	}{
		{"nil stays nil", nil, "bigint", nil},
		{"a time", at.In(time.FixedZone("PDT", -7*3600)), "timestamp with time zone", at},
		{"sub-microsecond time truncates to microseconds", time.Date(2026, 8, 28, 16, 4, 23, 123456789, time.UTC), "timestamp with time zone", atMicro},
		{"datetime text", "2026-08-28 16:04:23", "timestamp with time zone", at},
		{"RFC 3339 text", "2026-08-28T16:04:23Z", "timestamp with time zone", at},
		{"an integer flag", int64(1), "boolean", true},
		{"a zero flag", int64(0), "boolean", false},
		{"a bool", true, "boolean", true},
		{"an integer", int64(7), "bigint", int64(7)},
		{"an int32", int32(7), "bigint", int64(7)},
		{"an integer in a real", int64(2), "double precision", float64(2)},
		{"a float32 in a real", float32(2.5), "double precision", float64(2.5)},
		{"text in a blob", "abc", "bytea", []byte("abc")},
		{"a blob in text", []byte("abc"), "text", "abc"},
		{"a number in text", int64(42), "text", "42"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := convertForPostgres(tc.value, tc.dataType)
			if err != nil {
				t.Fatalf("convertForPostgres(%v, %q): %v", tc.value, tc.dataType, err)
			}
			if gotTime, ok := got.(time.Time); ok {
				if !gotTime.Equal(tc.want.(time.Time)) || gotTime.Location() != time.UTC {
					t.Fatalf("convertForPostgres(%v, %q) = %v, want %v in UTC", tc.value, tc.dataType, got, tc.want)
				}
				return
			}
			if gotBytes, ok := got.([]byte); ok {
				if string(gotBytes) != string(tc.want.([]byte)) {
					t.Fatalf("convertForPostgres(%v, %q) = %q, want %q", tc.value, tc.dataType, got, tc.want)
				}
				return
			}
			if got != tc.want {
				t.Fatalf("convertForPostgres(%v, %q) = %#v, want %#v", tc.value, tc.dataType, got, tc.want)
			}
		})
	}

	for _, tc := range []struct {
		value    any
		dataType string
	}{
		{"yesterday", "timestamp with time zone"},
		{"1", "bigint"},
		{1.5, "boolean"},
		{int64(1), "uuid"},
	} {
		if got, err := convertForPostgres(tc.value, tc.dataType); err == nil {
			t.Errorf("convertForPostgres(%#v, %q) = %#v, want an error", tc.value, tc.dataType, got)
		}
	}
}

func TestConvertForPostgres_AnEmptyBlobIsNotNull(t *testing.T) {
	t.Parallel()
	// modernc.org/sqlite scans x'' as a nil []byte, which pgx's COPY writes as NULL.
	got, err := convertForPostgres([]byte(nil), "bytea")
	if b, ok := got.([]byte); err != nil || !ok || b == nil {
		t.Fatalf("convertForPostgres(nil []byte, bytea) = %#v, %v; want a non-nil empty slice", got, err)
	}
}

func TestDependencyOrder(t *testing.T) {
	t.Parallel()
	got, err := dependencyOrder(
		[]string{"sessions", "photo_albums", "users", "group_members", "groups"},
		map[string][]string{
			"sessions":      {"users"},
			"photo_albums":  {"photo_albums", "users"},
			"group_members": {"groups", "users"},
		},
	)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"groups", "users", "group_members", "photo_albums", "sessions"}
	if !slices.Equal(got, want) {
		t.Fatalf("dependencyOrder = %v, want %v", got, want)
	}

	if _, err := dependencyOrder([]string{"a", "b"}, map[string][]string{"a": {"b"}, "b": {"a"}}); err == nil {
		t.Fatal("dependencyOrder accepted a cycle")
	}
}

func TestTableChecksumBuilder_DeterministicAcrossRowOrderAndTypes(t *testing.T) {
	cols := []columnSpec{
		{name: "id", dataType: "bigint"},
		{name: "name", dataType: "text"},
		{name: "flag", dataType: "boolean"},
		{name: "score", dataType: "double precision"},
		{name: "blob", dataType: "bytea"},
		{name: "created_at", dataType: "timestamp with time zone"},
	}

	convertRow := func(t *testing.T, raw []any) []any {
		t.Helper()
		out := make([]any, len(raw))
		for i, v := range raw {
			c, err := convertForPostgres(v, cols[i].dataType)
			if err != nil {
				t.Fatalf("convert col %s: %v", cols[i].name, err)
			}
			out[i] = c
		}
		return out
	}

	negZero := math.Copysign(0, -1)
	sqliteRow1 := convertRow(t, []any{int64(1), "ada", int64(1), int64(0), []byte{0x00, 0xff}, "2026-01-02 03:04:05.123456789"})
	sqliteRow2 := convertRow(t, []any{int64(2), nil, int64(0), math.NaN(), []byte(nil), nil})

	// Equivalent PostgreSQL-typed rows in opposite scan order.
	pgRow2 := convertRow(t, []any{int64(2), nil, false, math.Float64frombits(0x7ff8000000000001), []byte{}, nil})
	pgRow1 := convertRow(t, []any{int64(1), "ada", true, negZero, []byte{0x00, 0xff}, time.Date(2026, 1, 2, 3, 4, 5, 123456000, time.UTC)})

	sqliteHasher := newTableChecksumBuilder("users", cols)
	if err := sqliteHasher.AddRow(sqliteRow1); err != nil {
		t.Fatal(err)
	}
	if err := sqliteHasher.AddRow(sqliteRow2); err != nil {
		t.Fatal(err)
	}

	pgHasher := newTableChecksumBuilder("users", cols)
	if err := pgHasher.AddRow(pgRow2); err != nil {
		t.Fatal(err)
	}
	if err := pgHasher.AddRow(pgRow1); err != nil {
		t.Fatal(err)
	}

	if sqliteHasher.Sum() != pgHasher.Sum() {
		t.Fatalf("checksums differ for equivalent rows: sqlite=%s postgres=%s", sqliteHasher.Sum(), pgHasher.Sum())
	}
	if len(sqliteHasher.Sum()) != 64 {
		t.Fatalf("expected 64-char SHA-256 hex digest, got %q", sqliteHasher.Sum())
	}

	// Empty bytea must hash differently from SQL NULL bytea.
	nullBlobHasher := newTableChecksumBuilder("users", cols)
	_ = nullBlobHasher.AddRow(pgRow1)
	_ = nullBlobHasher.AddRow(convertRow(t, []any{int64(2), nil, false, math.NaN(), nil, nil}))
	if nullBlobHasher.Sum() == sqliteHasher.Sum() {
		t.Fatal("checksum failed to distinguish empty bytea from SQL NULL")
	}

	// Duplicate rows must change the checksum (unlike XOR-based accumulators).
	dupHasher := newTableChecksumBuilder("users", cols)
	_ = dupHasher.AddRow(sqliteRow1)
	_ = dupHasher.AddRow(sqliteRow1)
	emptyHasher := newTableChecksumBuilder("users", cols)
	if dupHasher.Sum() == emptyHasher.Sum() {
		t.Fatal("checksum canceled out duplicate rows")
	}

	// Mutating any value must change the checksum.
	mutatedHasher := newTableChecksumBuilder("users", cols)
	_ = mutatedHasher.AddRow(convertRow(t, []any{int64(1), "grace", true, 0.0, []byte{0x00, 0xff}, time.Date(2026, 1, 2, 3, 4, 5, 123456000, time.UTC)}))
	_ = mutatedHasher.AddRow(pgRow2)
	if mutatedHasher.Sum() == sqliteHasher.Sum() {
		t.Fatal("checksum did not change when a row value changed")
	}
}

func TestIntersectColumns_PreservesPostgresOrderAndOmitsNewerColumns(t *testing.T) {
	t.Parallel()
	pgCols := []columnSpec{
		{name: "id", dataType: "bigint"},
		{name: "username", dataType: "text"},
		{name: "recovery_phrase_words", dataType: "bigint"},
		{name: "created_at", dataType: "timestamp with time zone"},
	}
	sqliteCols := map[string]bool{
		"created_at":  true,
		"legacy_only": true,
		"id":          true,
		"username":    true,
	}
	got := intersectColumns(pgCols, sqliteCols)
	want := []columnSpec{
		{name: "id", dataType: "bigint"},
		{name: "username", dataType: "text"},
		{name: "created_at", dataType: "timestamp with time zone"},
	}
	if !slices.Equal(got, want) {
		t.Fatalf("intersectColumns = %+v, want %+v", got, want)
	}
}

func TestComputeTruncateTables_PreservesUnreferencedLegacySeedTables(t *testing.T) {
	t.Parallel()
	pgTables := []string{"calendars", "chat_servers", "chat_channels", "chat_channel_members", "file_content", "groups", "install", "users", "sessions"}
	refs := map[string][]string{
		"sessions":             {"users"},
		"chat_channels":        {"chat_servers"},
		"chat_channel_members": {"chat_channels", "groups", "users"},
	}
	// Legacy SQLite database with users, sessions, and groups only (no install, calendars, chat_*).
	sourceTables := map[string]bool{
		"users":    true,
		"sessions": true,
		"groups":   true,
	}

	got := computeTruncateTables(pgTables, refs, sourceTables)
	// chat_channel_members references groups & users so it must be truncated,
	// whereas calendars, chat_servers, chat_channels, and install keep their seed rows.
	want := []string{"chat_channel_members", "file_content", "groups", "users", "sessions"}
	if !slices.Equal(got, want) {
		t.Fatalf("computeTruncateTables = %v, want %v", got, want)
	}
}

func TestOpenSQLiteSnapshot_ReadsUncheckpointedWALWithoutMutatingSource(t *testing.T) {
	t.Parallel()
	// Build a WAL-mode database and leave a committed row uncheckpointed in the
	// -wal file by copying quark.db + quark.db-wal while the writer holds the WAL.
	writerDir := t.TempDir()
	writerPath := filepath.Join(writerDir, "quark.db")
	writerDB, err := sql.Open("sqlite", sqliteMigratorDSN(writerPath))
	if err != nil {
		t.Fatal(err)
	}
	defer writerDB.Close()

	for _, stmt := range []string{
		`PRAGMA journal_mode = WAL`,
		`PRAGMA wal_autocheckpoint = 0`,
		`CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT NOT NULL)`,
		`INSERT INTO users (id, username) VALUES (1, 'checkpointed')`,
		`PRAGMA wal_checkpoint(TRUNCATE)`,
		`INSERT INTO users (id, username) VALUES (2, 'wal_only')`,
	} {
		if _, err := writerDB.Exec(stmt); err != nil {
			t.Fatalf("%s: %v", stmt, err)
		}
	}

	// Copy the live main DB + uncheckpointed -wal (without -shm) into an isolated
	// directory simulating a device after an abrupt power cut.
	srcDir := t.TempDir()
	srcPath := filepath.Join(srcDir, "quark.db")
	srcWAL := srcPath + "-wal"
	if err := copyFileContents(writerPath, srcPath); err != nil {
		t.Fatal(err)
	}
	if err := copyFileContents(writerPath+"-wal", srcWAL); err != nil {
		t.Fatal(err)
	}

	origDBBytes, err := os.ReadFile(srcPath)
	if err != nil {
		t.Fatal(err)
	}
	origWALBytes, err := os.ReadFile(srcWAL)
	if err != nil {
		t.Fatal(err)
	}
	if len(origWALBytes) == 0 {
		t.Fatal("expected non-empty -wal file for uncheckpointed WAL test")
	}
	origDBInfo, _ := os.Stat(srcPath)
	origWALInfo, _ := os.Stat(srcWAL)

	snapshot, cleanup, err := openSQLiteSnapshot(srcPath)
	if err != nil {
		t.Fatalf("openSQLiteSnapshot: %v", err)
	}
	defer cleanup()

	var count int64
	var walUser string
	if err := snapshot.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if err := snapshot.QueryRow(`SELECT username FROM users WHERE id = 2`).Scan(&walUser); err != nil {
		t.Fatal(err)
	}
	if count != 2 || walUser != "wal_only" {
		t.Fatalf("snapshot read count=%d user2=%q, want 2, 'wal_only'", count, walUser)
	}

	// Verify neither quark.db nor quark.db-wal changed, and no -shm was created in srcDir.
	afterDBBytes, _ := os.ReadFile(srcPath)
	afterWALBytes, _ := os.ReadFile(srcWAL)
	afterDBInfo, _ := os.Stat(srcPath)
	afterWALInfo, _ := os.Stat(srcWAL)
	if !bytes.Equal(origDBBytes, afterDBBytes) || !origDBInfo.ModTime().Equal(afterDBInfo.ModTime()) {
		t.Fatal("openSQLiteSnapshot modified original quark.db")
	}
	if !bytes.Equal(origWALBytes, afterWALBytes) || !origWALInfo.ModTime().Equal(afterWALInfo.ModTime()) {
		t.Fatal("openSQLiteSnapshot modified original quark.db-wal")
	}
	if fileExists(srcPath + "-shm") {
		t.Fatal("openSQLiteSnapshot created a stray -shm file in the source directory")
	}
}

func TestValidateSQLiteSource_AcceptsLegacySchemaAndRejectsInvalidOrDirty(t *testing.T) {
	ctx := context.Background()

	t.Run("accepts legacy schema missing newer tables and columns", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "legacy.db")
		sqlDB, err := sql.Open("sqlite", sqliteMigratorDSN(path))
		if err != nil {
			t.Fatal(err)
		}
		for _, stmt := range []string{
			`CREATE TABLE schema_migrations (version INTEGER NOT NULL, dirty BOOLEAN NOT NULL)`,
			`INSERT INTO schema_migrations (version, dirty) VALUES (10, 0)`,
			`CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL, password_hash TEXT NOT NULL, recovery_phrase_hash TEXT NOT NULL)`,
			`INSERT INTO users (id, username, password_hash, recovery_phrase_hash) VALUES (1, 'legacy_ada', 'p', 'r')`,
		} {
			if _, err := sqlDB.Exec(stmt); err != nil {
				t.Fatalf("%s: %v", stmt, err)
			}
		}
		_ = sqlDB.Close()

		snap, cleanup, err := openSQLiteSnapshot(path)
		if err != nil {
			t.Fatalf("openSQLiteSnapshot: %v", err)
		}
		defer cleanup()

		tx, err := snap.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			t.Fatal(err)
		}
		defer func() { _ = tx.Rollback() }()

		tables, err := validateSQLiteSource(ctx, tx, path)
		if err != nil {
			t.Fatalf("validateSQLiteSource: %v", err)
		}
		if !tables["users"] || tables["music_tracks"] || tables["schema_migrations"] {
			t.Fatalf("unexpected source tables: %+v", tables)
		}
		cols, err := sqliteTableColumns(ctx, tx, "users")
		if err != nil {
			t.Fatalf("sqliteTableColumns: %v", err)
		}
		if !cols["username"] || cols["recovery_phrase_words"] {
			t.Fatalf("unexpected legacy users columns: %+v", cols)
		}
	})

	t.Run("rejects dirty schema_migrations", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "dirty.db")
		sqlDB, err := sql.Open("sqlite", sqliteMigratorDSN(path))
		if err != nil {
			t.Fatal(err)
		}
		for _, stmt := range []string{
			`CREATE TABLE schema_migrations (version INTEGER NOT NULL, dirty BOOLEAN NOT NULL)`,
			`INSERT INTO schema_migrations (version, dirty) VALUES (42, 1)`,
			`CREATE TABLE users (id INTEGER PRIMARY KEY)`,
		} {
			if _, err := sqlDB.Exec(stmt); err != nil {
				t.Fatal(err)
			}
		}
		_ = sqlDB.Close()

		snap, cleanup, err := openSQLiteSnapshot(path)
		if err != nil {
			t.Fatal(err)
		}
		defer cleanup()
		tx, _ := snap.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		defer func() { _ = tx.Rollback() }()
		if _, err := validateSQLiteSource(ctx, tx, path); err == nil || !strings.Contains(err.Error(), "dirty") {
			t.Fatalf("validateSQLiteSource on dirty db = %v, want dirty error", err)
		}
	})

	t.Run("rejects non-quark sqlite missing users table", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "other.db")
		sqlDB, err := sql.Open("sqlite", sqliteMigratorDSN(path))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := sqlDB.Exec(`CREATE TABLE notes (id INTEGER PRIMARY KEY)`); err != nil {
			t.Fatal(err)
		}
		_ = sqlDB.Close()

		snap, cleanup, err := openSQLiteSnapshot(path)
		if err != nil {
			t.Fatal(err)
		}
		defer cleanup()
		tx, _ := snap.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		defer func() { _ = tx.Rollback() }()
		if _, err := validateSQLiteSource(ctx, tx, path); err == nil || !strings.Contains(err.Error(), "missing users table") {
			t.Fatalf("validateSQLiteSource on non-quark db = %v, want missing users error", err)
		}
	})

	t.Run("rejects invalid non-sqlite file", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "garbage.db")
		if err := os.WriteFile(path, []byte("not a sqlite database"), 0600); err != nil {
			t.Fatal(err)
		}
		if _, _, err := openSQLiteSnapshot(path); err == nil || !strings.Contains(err.Error(), "not a valid SQLite") {
			t.Fatalf("openSQLiteSnapshot on garbage = %v, want invalid sqlite error", err)
		}
	})
}

func TestFingerprintSQLite_DeterministicAndIncludesWAL(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "quark.db")
	if err := os.WriteFile(dbPath, []byte("db-bytes-v1"), 0600); err != nil {
		t.Fatal(err)
	}
	fp1, err := fingerprintSQLite(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	fp2, err := fingerprintSQLite(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if fp1 != fp2 || len(fp1) != 64 {
		t.Fatalf("fingerprint not deterministic: %q vs %q", fp1, fp2)
	}
	if err := os.WriteFile(dbPath+"-wal", []byte("wal-frame-1"), 0600); err != nil {
		t.Fatal(err)
	}
	fpWithWAL, err := fingerprintSQLite(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if fpWithWAL == fp1 {
		t.Fatal("fingerprint did not change when -wal sidecar appeared")
	}
}

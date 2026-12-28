package db

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func writeFakeSQLiteFile(t *testing.T, dir string, content string) (string, []byte) {
	t.Helper()
	// Prefix with valid SQLite header magic for realistic tests.
	data := append([]byte("SQLite format 3\x00"), make([]byte, sqliteHeaderMinLen)...)
	data = append(data, []byte(content)...)
	path := filepath.Join(dir, SQLiteDBFilename)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	return path, data
}

func TestAutoMigrateSQLiteToPostgres_NoOpWhenNoSQLiteFile(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	called := false
	res, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			called = true
			return nil, nil
		},
		move: func(context.Context, MoveToPostgresParams) (MoveToPostgresResult, error) {
			called = true
			return MoveToPostgresResult{}, nil
		},
	})
	if err != nil {
		t.Fatalf("AutoMigrateSQLiteToPostgres: %v", err)
	}
	if res.Action != AutoMigrateNoOp {
		t.Fatalf("Action = %q, want %q", res.Action, AutoMigrateNoOp)
	}
	if called {
		t.Fatal("expected zero Postgres operations when quark.db does not exist")
	}
}

func TestAutoMigrateSQLiteToPostgres_FreshMigrationArchivesAndIsIdempotent(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	sqlitePath, origBytes := writeFakeSQLiteFile(t, dir, "payload-v1")
	walBytes := []byte("wal-payload-v1")
	if err := os.WriteFile(sqlitePath+"-wal", walBytes, 0600); err != nil {
		t.Fatal(err)
	}

	var committedReceipt *SQLiteMigrationReceipt
	moveCalls := 0
	readCalls := 0
	ops := autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			readCalls++
			return committedReceipt, nil
		},
		move: func(_ context.Context, p MoveToPostgresParams) (MoveToPostgresResult, error) {
			moveCalls++
			if !p.RecordReceipt {
				t.Error("expected AutoMigrate to request RecordReceipt=true")
			}
			tables := []MovedTable{
				{Table: "users", Rows: 2, Checksum: strings.Repeat("a", 64)},
				{Table: "file_content", Rows: 0, Rebuilt: true},
			}
			r := buildMigrationReceipt(p.SQLitePath, p.SourceFingerprint, p.ArchivedPath, tables, time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC))
			committedReceipt = &r
			return MoveToPostgresResult{Tables: tables, Receipt: &r, Elapsed: 50 * time.Millisecond}, nil
		},
	}

	res, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops)
	if err != nil {
		t.Fatalf("first auto-migrate: %v", err)
	}
	if res.Action != AutoMigrateCompleted {
		t.Fatalf("Action = %q, want %q", res.Action, AutoMigrateCompleted)
	}
	if moveCalls != 1 || readCalls != 1 {
		t.Fatalf("calls = (read=%d, move=%d), want (1, 1)", readCalls, moveCalls)
	}
	if fileExists(sqlitePath) || fileExists(sqlitePath+"-wal") {
		t.Fatal("original quark.db or quark.db-wal still exists after archive")
	}

	wantBackup := filepath.Join(dir, SQLiteBackupFilename)
	if res.ArchivedPath != wantBackup {
		t.Fatalf("ArchivedPath = %q, want %q", res.ArchivedPath, wantBackup)
	}
	gotBackupBytes, err := os.ReadFile(wantBackup)
	if err != nil || !bytes.Equal(gotBackupBytes, origBytes) {
		t.Fatalf("archived quark.db does not match original byte-for-byte: err=%v", err)
	}
	gotWALBytes, err := os.ReadFile(wantBackup + "-wal")
	if err != nil || !bytes.Equal(gotWALBytes, walBytes) {
		t.Fatalf("archived -wal does not match original byte-for-byte: err=%v", err)
	}

	receiptRaw, err := os.ReadFile(filepath.Join(dir, SQLiteReceiptFilename))
	if err != nil {
		t.Fatalf("read receipt sidecar: %v", err)
	}
	var diskReceipt SQLiteMigrationReceipt
	if err := json.Unmarshal(receiptRaw, &diskReceipt); err != nil {
		t.Fatalf("parse receipt sidecar: %v", err)
	}
	if diskReceipt.TotalRows != 2 || diskReceipt.SourceFingerprint != committedReceipt.SourceFingerprint || diskReceipt.ArchivedPath != wantBackup {
		t.Fatalf("unexpected receipt on disk: %+v", diskReceipt)
	}
	if !strings.Contains(res.Summary(), "Migrated SQLite database to PostgreSQL") {
		t.Errorf("unexpected summary: %s", res.Summary())
	}

	// Second boot must be a zero-overhead no-op.
	res2, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops)
	if err != nil {
		t.Fatalf("second auto-migrate: %v", err)
	}
	if res2.Action != AutoMigrateNoOp {
		t.Fatalf("second Action = %q, want %q", res2.Action, AutoMigrateNoOp)
	}
	if moveCalls != 1 || readCalls != 1 {
		t.Fatalf("second boot should not touch Postgres; calls = (read=%d, move=%d)", readCalls, moveCalls)
	}
}

func TestAutoMigrateSQLiteToPostgres_CrashBeforeCommitRetriesCleanly(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	sqlitePath, origBytes := writeFakeSQLiteFile(t, dir, "crash-before-commit")
	origInfo, _ := os.Stat(sqlitePath)

	failNext := true
	ops := autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			return nil, nil
		},
		move: func(_ context.Context, p MoveToPostgresParams) (MoveToPostgresResult, error) {
			if failNext {
				failNext = false
				return MoveToPostgresResult{}, errors.New("simulated crash before commit")
			}
			tables := []MovedTable{{Table: "users", Rows: 1, Checksum: strings.Repeat("b", 64)}}
			r := buildMigrationReceipt(p.SQLitePath, p.SourceFingerprint, p.ArchivedPath, tables, time.Now().UTC())
			return MoveToPostgresResult{Tables: tables, Receipt: &r}, nil
		},
	}

	if _, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops); err == nil {
		t.Fatal("expected first run to fail on simulated crash")
	}

	// Original quark.db must remain untouched, with no backup or receipt written.
	afterBytes, err := os.ReadFile(sqlitePath)
	afterInfo, _ := os.Stat(sqlitePath)
	if err != nil || !bytes.Equal(afterBytes, origBytes) || !origInfo.ModTime().Equal(afterInfo.ModTime()) {
		t.Fatal("failed migration modified quark.db")
	}
	if fileExists(filepath.Join(dir, SQLiteBackupFilename)) || fileExists(filepath.Join(dir, SQLiteReceiptFilename)) {
		t.Fatal("failed migration should not create archive or receipt")
	}

	// Retry on next boot succeeds cleanly.
	res, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops)
	if err != nil {
		t.Fatalf("retry after pre-commit crash: %v", err)
	}
	if res.Action != AutoMigrateCompleted {
		t.Fatalf("Action = %q, want %q", res.Action, AutoMigrateCompleted)
	}
	if fileExists(sqlitePath) || !fileExists(filepath.Join(dir, SQLiteBackupFilename)) || !fileExists(filepath.Join(dir, SQLiteReceiptFilename)) {
		t.Fatal("retry did not archive quark.db and write receipt")
	}
}

func TestAutoMigrateSQLiteToPostgres_CrashAfterCommitBeforeArchiveRecoversIdempotently(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	sqlitePath, origBytes := writeFakeSQLiteFile(t, dir, "committed-before-crash")
	fingerprint, err := fingerprintSQLite(sqlitePath)
	if err != nil {
		t.Fatal(err)
	}

	committed := &SQLiteMigrationReceipt{
		Version:           migrationReceiptVersion,
		MigratedAt:        time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC),
		SourcePath:        sqlitePath,
		SourceFingerprint: fingerprint,
		TotalRows:         12,
		Tables:            []MovedTableReceipt{{Table: "users", Rows: 2, Checksum: strings.Repeat("c", 64)}},
	}

	moveCalled := false
	ops := autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			return committed, nil
		},
		move: func(context.Context, MoveToPostgresParams) (MoveToPostgresResult, error) {
			moveCalled = true
			return MoveToPostgresResult{}, errors.New("should never re-run move after commit")
		},
	}

	res, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops)
	if err != nil {
		t.Fatalf("recovery boot: %v", err)
	}
	if moveCalled {
		t.Fatal("recovery boot unexpectedly re-ran MoveToPostgres")
	}
	if res.Action != AutoMigrateRecoveredArchive {
		t.Fatalf("Action = %q, want %q", res.Action, AutoMigrateRecoveredArchive)
	}
	if fileExists(sqlitePath) {
		t.Fatal("quark.db was not archived during recovery")
	}
	gotBackup, err := os.ReadFile(filepath.Join(dir, SQLiteBackupFilename))
	if err != nil || !bytes.Equal(gotBackup, origBytes) {
		t.Fatalf("archived backup mismatch after recovery: err=%v", err)
	}
	if !fileExists(filepath.Join(dir, SQLiteReceiptFilename)) {
		t.Fatal("recovery did not write receipt sidecar")
	}

	// Next boot is a no-op.
	res2, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, ops)
	if err != nil || res2.Action != AutoMigrateNoOp {
		t.Fatalf("post-recovery boot = %+v, %v; want AutoMigrateNoOp", res2, err)
	}
}

func TestAutoMigrateSQLiteToPostgres_RefusesMismatchedCommittedFingerprint(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	sqlitePath, origBytes := writeFakeSQLiteFile(t, dir, "different-db")

	moveCalled := false
	_, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			return &SQLiteMigrationReceipt{
				Version:           migrationReceiptVersion,
				SourceFingerprint: strings.Repeat("f", 64),
			}, nil
		},
		move: func(context.Context, MoveToPostgresParams) (MoveToPostgresResult, error) {
			moveCalled = true
			return MoveToPostgresResult{}, nil
		},
	})
	if err == nil || !strings.Contains(err.Error(), "different SQLite database") {
		t.Fatalf("mismatched fingerprint = %v, want refusal", err)
	}
	if moveCalled {
		t.Fatal("should not run MoveToPostgres when PostgreSQL already has a receipt for a different database")
	}
	afterBytes, _ := os.ReadFile(sqlitePath)
	if !bytes.Equal(afterBytes, origBytes) {
		t.Fatal("mismatched fingerprint refusal altered quark.db")
	}
}

func TestAutoMigrateSQLiteToPostgres_DoesNotClobberExistingBackup(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	sqlitePath, origBytes := writeFakeSQLiteFile(t, dir, "new-db")
	existingBackup := filepath.Join(dir, SQLiteBackupFilename)
	oldBackupBytes := []byte("earlier-backup-do-not-clobber")
	if err := os.WriteFile(existingBackup, oldBackupBytes, 0600); err != nil {
		t.Fatal(err)
	}

	res, err := autoMigrateSQLiteToPostgres(context.Background(), AutoMigrateParams{
		DataDir:     dir,
		PostgresURL: "postgres://quark:secret@localhost:5432/quark",
	}, autoMigrateOps{
		readReceipt: func(context.Context, string) (*SQLiteMigrationReceipt, error) {
			return nil, nil
		},
		move: func(_ context.Context, p MoveToPostgresParams) (MoveToPostgresResult, error) {
			tables := []MovedTable{{Table: "users", Rows: 1, Checksum: strings.Repeat("d", 64)}}
			r := buildMigrationReceipt(p.SQLitePath, p.SourceFingerprint, p.ArchivedPath, tables, time.Now().UTC())
			return MoveToPostgresResult{Tables: tables, Receipt: &r}, nil
		},
	})
	if err != nil {
		t.Fatalf("auto-migrate with existing backup: %v", err)
	}
	if res.ArchivedPath == existingBackup {
		t.Fatalf("expected non-clobbering archive path, got %q", res.ArchivedPath)
	}
	gotOld, _ := os.ReadFile(existingBackup)
	if !bytes.Equal(gotOld, oldBackupBytes) {
		t.Fatal("existing backup was overwritten")
	}
	gotNew, _ := os.ReadFile(res.ArchivedPath)
	if !bytes.Equal(gotNew, origBytes) || fileExists(sqlitePath) {
		t.Fatal("new quark.db was not archived cleanly to fallback path")
	}
}

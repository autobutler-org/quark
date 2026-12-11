package backup

import (
	"context"
	"database/sql"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
)

func TestPGDumpArgs(t *testing.T) {
	base := db.PostgresConnInfo{
		Host:     "127.0.0.1",
		Port:     5432,
		Database: "quark",
		User:     "quark",
		Password: "secret-password",
		Schema:   "public",
		SSLMode:  "disable",
	}

	fullPublic := pgDumpArgs(base, "/tmp/out.dump", nil)
	wantPublic := []string{
		"--format=custom", "--no-owner", "--no-acl",
		"--host=127.0.0.1", "--port=5432", "--username=quark", "--dbname=quark",
		"--schema=public", "--file=/tmp/out.dump",
	}
	if !reflect.DeepEqual(fullPublic, wantPublic) {
		t.Errorf("pgDumpArgs(public) =\n  %v\nwant\n  %v", fullPublic, wantPublic)
	}
	for _, arg := range fullPublic {
		if strings.Contains(arg, "secret-password") {
			t.Errorf("pgDumpArgs leaked password in arg %q", arg)
		}
	}

	customSchema := base
	customSchema.Schema = "quark_test_abc"
	fullSchema := pgDumpArgs(customSchema, "/tmp/out.dump", nil)
	if !slices.Contains(fullSchema, "--schema=quark_test_abc") {
		t.Errorf("pgDumpArgs(custom schema) = %v, want --schema=quark_test_abc", fullSchema)
	}

	subset := pgDumpArgs(customSchema, "/tmp/vault.dump", []string{"vault_keys", "vault_items"})
	for _, want := range []string{"--data-only", "--table=quark_test_abc.vault_keys", "--table=quark_test_abc.vault_items"} {
		if !slices.Contains(subset, want) {
			t.Errorf("pgDumpArgs(subset) = %v, want %q", subset, want)
		}
	}
}

func TestPGRestoreArgs(t *testing.T) {
	base := db.PostgresConnInfo{
		Host:     "127.0.0.1",
		Port:     5432,
		Database: "quark",
		User:     "quark",
		Password: "secret-password",
		Schema:   "public",
	}

	fullPublic := pgRestoreArgs(base, "/tmp/in.dump", nil)
	wantPublic := []string{
		"--no-owner", "--no-acl", "--single-transaction", "--exit-on-error",
		"--host=127.0.0.1", "--port=5432", "--username=quark", "--dbname=quark",
		"--schema=public", "--clean", "--if-exists",
		"/tmp/in.dump",
	}
	if !reflect.DeepEqual(fullPublic, wantPublic) {
		t.Errorf("pgRestoreArgs(public) =\n  %v\nwant\n  %v", fullPublic, wantPublic)
	}

	customSchema := base
	customSchema.Schema = "quark_test_abc"
	subset := pgRestoreArgs(customSchema, "/tmp/in.dump", []string{"vault_keys", "vault_items"})
	if slices.Contains(subset, "--clean") {
		t.Errorf("pgRestoreArgs(subset) unexpectedly includes --clean: %v", subset)
	}
	for _, want := range []string{"--data-only", "--schema=quark_test_abc", "--table=vault_keys", "--table=vault_items"} {
		if !slices.Contains(subset, want) {
			t.Errorf("pgRestoreArgs(subset) = %v, want %q", subset, want)
		}
	}
}

func TestPGCommandEnv(t *testing.T) {
	env := pgCommandEnv(db.PostgresConnInfo{Password: "hunter2", SSLMode: "disable"})
	want := []string{"PGPASSWORD=hunter2", "PGSSLMODE=disable"}
	if !reflect.DeepEqual(env, want) {
		t.Errorf("pgCommandEnv = %v, want %v", env, want)
	}
}

func withMockPGRunner(t *testing.T, r pgCommandRunner) {
	t.Helper()
	prev := pgRunner
	pgRunner = r
	t.Cleanup(func() { pgRunner = prev })
}

func TestExportPostgresDump_MissingBinary(t *testing.T) {
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(string) (string, error) { return "", exec.ErrNotFound },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark"}, nil
		},
		run: func(context.Context, string, []string, []string) ([]byte, error) {
			t.Fatal("run should not be called when pg_dump is missing")
			return nil, nil
		},
	})

	dir := t.TempDir()
	_, err := exportPostgresDump(context.Background(), nil, dir, backupPostgresFilename, nil, nil)
	if !errors.Is(err, ErrPostgresToolsNotFound) {
		t.Fatalf("exportPostgresDump = %v, want ErrPostgresToolsNotFound", err)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Errorf("missing binary left files behind: %v", entries)
	}
}

func TestExportPostgresDump_SuccessBindingAndCleanup(t *testing.T) {
	var gotArgs, gotEnv []string
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(name string) (string, error) { return "/usr/bin/" + name, nil },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{
				Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark",
				Password: "super-secret-password", Schema: "public", SSLMode: "disable",
			}, nil
		},
		run: func(_ context.Context, _ string, args []string, env []string) ([]byte, error) {
			gotArgs = slices.Clone(args)
			gotEnv = slices.Clone(env)
			for _, a := range args {
				if outPath, ok := strings.CutPrefix(a, "--file="); ok {
					return nil, os.WriteFile(outPath, []byte("PGDMP-fake-dump"), 0o600)
				}
			}
			return nil, errors.New("missing --file arg")
		},
	})

	dir := t.TempDir()
	key := []byte("0123456789abcdef0123456789abcdef")
	outPath, err := exportPostgresDump(context.Background(), nil, dir, backupPostgresFilename, nil, key)
	if err != nil {
		t.Fatalf("exportPostgresDump: %v", err)
	}
	if outPath != filepath.Join(dir, backupPostgresFilename) {
		t.Errorf("outPath = %q, want %q", outPath, filepath.Join(dir, backupPostgresFilename))
	}
	if !slices.Contains(gotEnv, "PGPASSWORD=super-secret-password") {
		t.Errorf("env missing PGPASSWORD: %v", gotEnv)
	}
	for _, a := range gotArgs {
		if strings.Contains(a, "super-secret-password") {
			t.Errorf("password leaked into args: %v", gotArgs)
		}
	}
	// Verify MAC binding file exists and passes verification.
	macPath := outPath + bindingSuffix
	if _, err := os.Stat(macPath); err != nil {
		t.Fatalf("expected binding file %s: %v", macPath, err)
	}
	if err := checkFileBindingWithKey(dir, backupPostgresFilename, key); err != nil {
		t.Fatalf("checkFileBindingWithKey: %v", err)
	}
	// Tampering with the dump invalidates the binding.
	if err := os.WriteFile(outPath, []byte("tampered"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := checkFileBindingWithKey(dir, backupPostgresFilename, key); !errors.Is(err, ErrBackupNotFromThisQuark) {
		t.Errorf("tampered dump binding = %v, want ErrBackupNotFromThisQuark", err)
	}
}

func TestExportPostgresDump_FailureRemovesTemp(t *testing.T) {
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(name string) (string, error) { return "/usr/bin/" + name, nil },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{
				Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark",
				Password: "super-secret-password", Schema: "public",
			}, nil
		},
		run: func(_ context.Context, _ string, args []string, _ []string) ([]byte, error) {
			for _, a := range args {
				if outPath, ok := strings.CutPrefix(a, "--file="); ok {
					_ = os.WriteFile(outPath, []byte("partial"), 0o600)
				}
			}
			return []byte("pg_dump: connection refused"), errors.New("exit status 1")
		},
	})

	dir := t.TempDir()
	_, err := exportPostgresDump(context.Background(), nil, dir, backupPostgresFilename, nil, nil)
	if err == nil {
		t.Fatal("expected error from failed pg_dump")
	}
	if strings.Contains(err.Error(), "super-secret-password") {
		t.Errorf("error leaked password: %v", err)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Errorf("failed export left files behind: %v", entries)
	}
}

func TestImportPostgresDump_MissingFileAndMissingBinary(t *testing.T) {
	dir := t.TempDir()
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(name string) (string, error) { return "/usr/bin/" + name, nil },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark"}, nil
		},
		run: func(context.Context, string, []string, []string) ([]byte, error) {
			t.Fatal("run should not be called for missing file")
			return nil, nil
		},
	})

	err := importPostgresDump(context.Background(), nil, filepath.Join(dir, backupPostgresFilename), nil)
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("missing dump err = %v, want fs.ErrNotExist", err)
	}
	if strings.Contains(err.Error(), dir) {
		t.Errorf("error leaked host directory %q: %v", dir, err)
	}

	// Create the dump file, then simulate missing pg_restore.
	dumpPath := filepath.Join(dir, backupPostgresFilename)
	if err := os.WriteFile(dumpPath, []byte("PGDMP"), 0o600); err != nil {
		t.Fatal(err)
	}
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(string) (string, error) { return "", exec.ErrNotFound },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark"}, nil
		},
		run: func(context.Context, string, []string, []string) ([]byte, error) {
			t.Fatal("run should not be called when pg_restore is missing")
			return nil, nil
		},
	})
	if err := importPostgresDump(context.Background(), nil, dumpPath, nil); !errors.Is(err, ErrPostgresToolsNotFound) {
		t.Fatalf("missing pg_restore err = %v, want ErrPostgresToolsNotFound", err)
	}
}

func TestImportPostgresDump_Success(t *testing.T) {
	dir := t.TempDir()
	dumpPath := filepath.Join(dir, backupPostgresFilename)
	if err := os.WriteFile(dumpPath, []byte("PGDMP"), 0o600); err != nil {
		t.Fatal(err)
	}

	var gotName string
	var gotArgs, gotEnv []string
	withMockPGRunner(t, pgCommandRunner{
		lookPath: func(name string) (string, error) { return "/usr/bin/" + name, nil },
		connInfo: func(context.Context, *sql.DB) (db.PostgresConnInfo, error) {
			return db.PostgresConnInfo{
				Host: "127.0.0.1", Port: 5432, Database: "quark", User: "quark",
				Password: "pw", Schema: "quark_test_1", SSLMode: "disable",
			}, nil
		},
		run: func(_ context.Context, name string, args []string, env []string) ([]byte, error) {
			gotName = name
			gotArgs = slices.Clone(args)
			gotEnv = slices.Clone(env)
			return nil, nil
		},
	})

	if err := importPostgresDump(context.Background(), nil, dumpPath, nil); err != nil {
		t.Fatalf("importPostgresDump: %v", err)
	}
	if gotName != "/usr/bin/pg_restore" {
		t.Errorf("command = %q, want /usr/bin/pg_restore", gotName)
	}
	if !slices.Contains(gotArgs, "--clean") || !slices.Contains(gotArgs, "--schema=quark_test_1") || !slices.Contains(gotArgs, dumpPath) {
		t.Errorf("unexpected pg_restore args: %v", gotArgs)
	}
	if !slices.Contains(gotEnv, "PGPASSWORD=pw") {
		t.Errorf("env missing PGPASSWORD: %v", gotEnv)
	}
}

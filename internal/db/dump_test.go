package db_test

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestDumpAndRestoreSQLite_RoundTrip(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	if _, err := live.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "ada", PasswordHash: "h", RecoveryPhraseHash: "r",
	}); err != nil {
		t.Fatal(err)
	}

	dumpPath := filepath.Join(t.TempDir(), "quark_backup.db")
	if err := db.DumpSQLite(ctx, live.Db, dumpPath); err != nil {
		t.Fatalf("DumpSQLite: %v", err)
	}
	info, err := os.Stat(dumpPath)
	if err != nil || info.Size() == 0 {
		t.Fatalf("expected non-empty dump at %s: %v", dumpPath, err)
	}

	// Mutate live DB after dump.
	if _, err := live.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "ephemeral", PasswordHash: "h", RecoveryPhraseHash: "r",
	}); err != nil {
		t.Fatal(err)
	}

	if err := db.RestoreSQLite(ctx, live.Db, dumpPath); err != nil {
		t.Fatalf("RestoreSQLite: %v", err)
	}
	if _, err := live.Queries.GetUserByUsername(ctx, "ada"); err != nil {
		t.Errorf("expected ada after restore: %v", err)
	}
	if _, err := live.Queries.GetUserByUsername(ctx, "ephemeral"); err == nil {
		t.Errorf("expected ephemeral gone after restore")
	}
}

func TestRestoreSQLite_MissingDumpDoesNotLeakHostPath(t *testing.T) {
	ctx := context.Background()
	live := dbtest.NewDB(t)
	dir := t.TempDir()
	err := db.RestoreSQLite(ctx, live.Db, filepath.Join(dir, "quark_backup.db"))
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("RestoreSQLite missing file = %v, want fs.ErrNotExist", err)
	}
	if strings.Contains(err.Error(), dir) {
		t.Errorf("error %q leaked host directory %q", err.Error(), dir)
	}
}

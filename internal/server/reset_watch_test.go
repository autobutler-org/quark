package server

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/autobutler-org/quark/internal/db"
)

func openResetWatchInstance(t *testing.T, path string) *db.DatabaseSqlc {
	t.Helper()
	sqlDB, err := sql.Open("sqlite", db.DSN(path))
	if err != nil {
		t.Fatalf("open database: %v", err)
	}
	t.Cleanup(func() { sqlDB.Close() })
	return &db.DatabaseSqlc{Db: sqlDB, Queries: db.New(sqlDB)}
}

func twoResetWatchInstances(t *testing.T) (resetting, watching *db.DatabaseSqlc) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "quark.db")
	resetting = openResetWatchInstance(t, path)
	if err := db.ResetDatabase(resetting); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	return resetting, openResetWatchInstance(t, path)
}

func startResetWatch(t *testing.T, database *db.DatabaseSqlc) <-chan struct{} {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	reset := make(chan struct{})
	installID, err := watchInstallReset(ctx, database.Queries, 10*time.Millisecond, func() { close(reset) })
	if err != nil {
		t.Fatalf("watch: %v", err)
	}
	if installID == "" {
		t.Fatal("watch reported no install id")
	}
	return reset
}

func TestWatchInstallReset_FiresWhenAnotherInstanceResetsTheDatabase(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if err := db.ResetDatabase(resetting); err != nil {
		t.Fatalf("reset: %v", err)
	}
	select {
	case <-reset:
	case <-time.After(10 * time.Second):
		t.Fatal("the other instance was never told the install was reset")
	}
}

func TestWatchInstallReset_FiresWhenAnotherInstanceRotatesTheInstallID(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if err := resetting.Queries.RotateInstallID(t.Context(), db.NewInstallID()); err != nil {
		t.Fatalf("rotate: %v", err)
	}
	select {
	case <-reset:
	case <-time.After(10 * time.Second):
		t.Fatal("the other instance was never told the install was reset")
	}
}

func TestWatchInstallReset_StaysQuietWhileTheInstallStands(t *testing.T) {
	resetting, watching := twoResetWatchInstances(t)
	reset := startResetWatch(t, watching)

	if _, err := resetting.Db.Exec(`UPDATE calendars SET name = 'Personal' WHERE is_default = 1`); err != nil {
		t.Fatalf("write: %v", err)
	}
	select {
	case <-reset:
		t.Fatal("watch reported a reset that did not happen")
	case <-time.After(100 * time.Millisecond):
	}
}

package server

import (
	"context"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func twoResetWatchInstances(t *testing.T) (resetting, watching *db.DatabaseSqlc) {
	t.Helper()
	return dbtest.NewDBPair(t)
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

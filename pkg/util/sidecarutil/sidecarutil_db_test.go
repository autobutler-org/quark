package sidecarutil_test

import (
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestManager_PostgresAdvisoryLockSerializesAcrossInstances(t *testing.T) {
	database := dbtest.NewDB(t)
	mgrA := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:   storageutil.VersionsDirName,
		LogPrefix: "versions-a",
		Database:  database,
	})
	mgrB := sidecarutil.NewManager(sidecarutil.ManagerConfig{
		DirName:   storageutil.VersionsDirName,
		LogPrefix: "versions-b",
		Database:  database,
	})

	unlockA := mgrA.Lock("docs/report.qdoc")

	var acquiredB atomic.Bool
	doneB := make(chan struct{})
	go func() {
		defer close(doneB)
		unlockB := mgrB.Lock("docs/report.qdoc")
		acquiredB.Store(true)
		unlockB()
	}()

	// Manager B must wait on PostgreSQL's advisory lock until Manager A unlocks.
	time.Sleep(100 * time.Millisecond)
	if acquiredB.Load() {
		unlockA()
		t.Fatal("Manager B acquired lock while Manager A still held it")
	}

	unlockA()
	select {
	case <-doneB:
	case <-time.After(5 * time.Second):
		t.Fatal("Manager B did not acquire lock after Manager A unlocked")
	}
	if !acquiredB.Load() {
		t.Fatal("Manager B never marked lock acquired")
	}
}

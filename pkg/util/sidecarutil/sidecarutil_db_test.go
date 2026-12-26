package sidecarutil_test

import (
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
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

	// Wait until Manager B is actively blocked on PostgreSQL's advisory lock.
	lockPath := mgrA.Path("docs/report.qdoc")
	testkit.Eventually(t, 5*time.Second, func() bool {
		var waiting int
		// cspell:ignore locktype classid objid
		if err := database.Db.QueryRow(`
			SELECT COUNT(*) FROM pg_locks
			WHERE locktype = 'advisory'
			  AND NOT granted
			  AND ((classid::bigint << 32) | (objid::bigint & 4294967295))
			      = hashtextextended(current_schema() || ':sidecar:' || $1, 0)`, lockPath).Scan(&waiting); err != nil {
			t.Fatalf("query pg_locks: %v", err)
		}
		return waiting == 1
	})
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

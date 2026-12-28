package db_test

import (
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// TestLockInstanceID: one process holds an instance id at a time, other ids
// stay free, and releasing it hands it over (#5625).
func TestLockInstanceID(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	lock := func(id string, wait time.Duration) (*db.InstanceLock, error) {
		return db.LockInstanceID(t.Context(), db.LockInstanceIDParams{Database: database, InstanceID: id, Wait: wait})
	}
	first, err := lock("pod-a", time.Millisecond)
	if err != nil {
		t.Fatalf("first lock: %v", err)
	}
	if _, err := lock("pod-a", time.Millisecond); !errors.Is(err, db.ErrInstanceIDInUse) {
		t.Fatalf("second lock on the same id: err = %v, want ErrInstanceIDInUse", err)
	}
	other, err := lock("pod-b", time.Millisecond)
	if err != nil {
		t.Fatalf("lock on another id: %v", err)
	}
	other.Release()

	go func() {
		time.Sleep(200 * time.Millisecond)
		first.Release()
	}()
	again, err := lock("pod-a", 10*time.Second)
	if err != nil {
		t.Fatalf("lock while its holder stops: %v", err)
	}
	again.Release()

	var none *db.InstanceLock
	none.Release()
}

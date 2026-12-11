package server

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestRunPeriodically_RunsOncePerIntervalAcrossInstances(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	var runs atomic.Int64
	var instances sync.WaitGroup
	for range 2 {
		instances.Go(func() {
			runPeriodically(ctx, database.Queries, "test-task", 2*time.Second, func() { runs.Add(1) })
		})
	}
	t.Cleanup(func() {
		cancel()
		instances.Wait()
	})

	time.Sleep(500 * time.Millisecond)
	if got := runs.Load(); got != 1 {
		t.Fatalf("the task ran %d time(s) in its first interval, want 1", got)
	}
	deadline := time.Now().Add(5 * time.Second)
	for runs.Load() < 2 {
		if time.Now().After(deadline) {
			t.Fatal("the task did not run again in a later interval")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func TestRunPeriodically_SkipsATaskAnotherInstanceJustRan(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if err := database.Queries.EnsureMaintenanceRun(ctx, "test-task"); err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.ClaimMaintenanceRun(ctx, db.ClaimMaintenanceRunParams{
		Owner: "another instance", Name: "test-task", IntervalSeconds: 3600,
	}); err != nil {
		t.Fatal(err)
	}

	runCtx, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	defer cancel()
	ran := false
	runPeriodically(runCtx, database.Queries, "test-task", time.Hour, func() { ran = true })
	if ran {
		t.Error("the task ran again inside the interval another instance ran it in")
	}
}

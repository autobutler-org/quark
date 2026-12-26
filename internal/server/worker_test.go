package server

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
)

func TestRunPeriodically_RunsOncePerIntervalAcrossInstances(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	var runs atomic.Int64
	var instances sync.WaitGroup
	for range 2 {
		instances.Go(func() {
			runPeriodically(ctx, database.Queries, "test-task", time.Second, func() { runs.Add(1) })
		})
	}
	t.Cleanup(func() {
		cancel()
		instances.Wait()
	})

	testkit.Eventually(t, 5*time.Second, func() bool { return runs.Load() >= 1 })
	time.Sleep(150 * time.Millisecond)
	if got := runs.Load(); got != 1 {
		t.Fatalf("the task ran %d time(s) in its first interval, want 1", got)
	}
	if _, err := database.Db.ExecContext(ctx, `UPDATE maintenance_runs SET started_at = '2000-01-01 00:00:00' WHERE name = 'test-task'`); err != nil {
		t.Fatal(err)
	}
	testkit.Eventually(t, 5*time.Second, func() bool { return runs.Load() >= 2 })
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
	if claimMaintenanceTurn(ctx, database.Queries, "test-task", time.Hour, "this instance") {
		t.Fatal("claimMaintenanceTurn claimed a task another instance just ran")
	}

	runCtx, cancel := context.WithTimeout(ctx, 50*time.Millisecond)
	defer cancel()
	ran := false
	runPeriodically(runCtx, database.Queries, "test-task", time.Hour, func() { ran = true })
	if ran {
		t.Error("the task ran again inside the interval another instance ran it in")
	}
}

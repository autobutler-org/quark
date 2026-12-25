package server

import (
	"context"
	"log"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// runPeriodically runs a maintenance task once per interval across every instance
// on one database (#2966), until ctx is done.
func runPeriodically(ctx context.Context, queries db.Querier, name string, interval time.Duration, run func()) {
	owner := storageutil.InstanceOwner()
	ticker := time.NewTicker(interval / 10)
	defer ticker.Stop()
	for {
		if claimMaintenanceTurn(ctx, queries, name, interval, owner) {
			run()
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func claimMaintenanceTurn(ctx context.Context, queries db.Querier, name string, interval time.Duration, owner string) bool {
	err := queries.EnsureMaintenanceRun(ctx, name)
	var claimed int64
	if err == nil {
		claimed, err = queries.ClaimMaintenanceRun(ctx, db.ClaimMaintenanceRunParams{
			Owner:           owner,
			Name:            name,
			IntervalSeconds: int64(interval.Seconds()),
		})
	}
	if err != nil {
		if ctx.Err() == nil {
			log.Printf("[maintenance] take the turn for %s: %v", name, err)
		}
		return false
	}
	return claimed > 0
}

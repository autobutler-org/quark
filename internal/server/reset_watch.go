package server

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// defaultResetWatchInterval is how often watchInstallReset reads the install id,
// and so the longest an instance keeps serving after a reset it did not perform.
const defaultResetWatchInterval = 2 * time.Second

// watchInstallReset reads the install id, then keeps reading it in the background
// until ctx is done, and calls onReset when it changes (#3085).
func watchInstallReset(ctx context.Context, queries db.Querier, interval time.Duration, onReset func()) (string, error) {
	if queries == nil || onReset == nil {
		return "", errors.New("queries and onReset are required")
	}
	if interval <= 0 {
		interval = defaultResetWatchInterval
	}
	booted, err := queries.GetInstallID(ctx)
	if err != nil {
		return "", fmt.Errorf("failed to read the install id: %w", err)
	}

	go func() {
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
			current, err := queries.GetInstallID(ctx)
			if err != nil {
				slog.Debug("server: failed to read the install id", "err", err)
				continue
			}
			if current != booted {
				onReset()
				return
			}
		}
	}()
	return booted, nil
}

package push

import (
	"context"
	"log/slog"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

type countingRelay struct{ wakes atomic.Int32 }

func (r *countingRelay) SendWake(context.Context, string, bool) error {
	r.wakes.Add(1)
	return nil
}

// TestScheduleWake_SendsOneWakeForABurst runs on synctest's clock, which stands
// still while anything runs, so a busy machine can't stretch the burst.
func TestScheduleWake_SendsOneWakeForABurst(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		relay := &countingRelay{}
		d := &Dispatcher{
			relay:    relay,
			debounce: 2 * time.Second,
			logger:   slog.Default(),
			pending:  map[pendingKey]*time.Timer{},
		}
		for range 3 {
			d.scheduleWake(t.Context(), "ios", "token", false)
			time.Sleep(500 * time.Millisecond)
		}
		if got := relay.wakes.Load(); got != 0 {
			t.Fatalf("%d wakes before the window ended, want 0", got)
		}
		time.Sleep(10 * time.Second)
		if got := relay.wakes.Load(); got != 1 {
			t.Fatalf("%d wakes for three messages in one window, want 1", got)
		}
		d.scheduleWake(t.Context(), "ios", "token", false)
		time.Sleep(10 * time.Second)
		if got := relay.wakes.Load(); got != 2 {
			t.Fatalf("%d wakes after a message in a new window, want 2", got)
		}
	})
}

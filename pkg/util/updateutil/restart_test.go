package updateutil

import (
	"testing"
	"time"
)

// TestScheduleRestartUsesTheExitInPlaceWhenScheduled: the exit a scheduled
// restart performs is the one in place when it was scheduled, not whatever
// is in place when its goroutine starts. A test that restored os.Exit before
// that goroutine ran ended the whole test binary mid-run (#4655's CI).
func TestScheduleRestartUsesTheExitInPlaceWhenScheduled(t *testing.T) {
	later := make(chan int, 1)
	t.Cleanup(SetRestartExitForTest(func(code int) { later <- code }))
	scheduled := make(chan int, 1)
	restore := SetRestartExitForTest(func(code int) { scheduled <- code })
	if err := ScheduleRestart(); err != nil {
		t.Fatalf("ScheduleRestart: %v", err)
	}
	restore()

	select {
	case <-scheduled:
	case <-later:
		t.Fatal("the restart ran the exit put in place after it was scheduled")
	case <-time.After(5 * time.Second):
		t.Fatal("the restart never exited")
	}
}

package updateutil

import (
	"testing"
	"time"
)

// A scheduled restart exits through the seam in place when it was scheduled.
// A test's cleanup restores the real os.Exit as soon as the test returns, and
// a restart goroutine that read the seam only after that ended the test binary
// with "unexpected call to os.Exit(0) during test" (#4652). The outer seam
// stands in for os.Exit, so a regression fails here instead of exiting.
func TestScheduleRestartUsesExitInPlaceWhenScheduled(t *testing.T) {
	exited := make(chan string, 2)
	t.Cleanup(SetRestartExitForTest(func(int) { exited <- "restored" }))
	restore := SetRestartExitForTest(func(int) { exited <- "scheduled" })

	if err := ScheduleRestart(); err != nil {
		t.Fatal(err)
	}
	restore() // what the test's cleanup does the moment it returns

	select {
	case got := <-exited:
		if got != "scheduled" {
			t.Fatalf("restart exited through the %s seam, want the one in place when it was scheduled", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("restart never exited")
	}
}

package admin

import (
	"errors"
	"testing"
	"time"
)

func TestGetRestartStatus(t *testing.T) {
	cases := []struct {
		name         string
		invocationID string
		value        string
		want         RestartReason
	}{
		{"systemd", "inv-1", "", RestartReasonNone},
		{"env 1", "", "1", RestartReasonNone},
		{"env true", "", "true", RestartReasonNone},
		{"unset", "", "", RestartReasonNotSupervised},
		{"env 0", "", "0", RestartReasonNotSupervised},
		{"env yes", "", "yes", RestartReasonNotSupervised},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("INVOCATION_ID", tc.invocationID)
			t.Setenv(SupervisedEnv, tc.value)
			got := GetRestartStatus()
			if got.Reason != tc.want || got.Available != (tc.want == RestartReasonNone) {
				t.Errorf("GetRestartStatus = %+v, want reason %q", got, tc.want)
			}
		})
	}
}

func TestRestart(t *testing.T) {
	exits := make(chan int, 2)
	t.Cleanup(SetRestartExitForTest(func(code int) { exits <- code }))

	t.Setenv("INVOCATION_ID", "")
	t.Setenv(SupervisedEnv, "")
	if err := Restart(); !errors.Is(err, ErrUnsupervised) {
		t.Fatalf("unsupervised Restart err = %v, want ErrUnsupervised", err)
	}

	t.Setenv(SupervisedEnv, "1")
	if err := Restart(); err != nil {
		t.Fatal(err)
	}
	if err := Restart(); !errors.Is(err, ErrRestartInProgress) {
		t.Fatalf("second Restart err = %v, want ErrRestartInProgress", err)
	}
	if code := <-exits; code != 0 {
		t.Errorf("exit code = %d, want 0", code)
	}
	if len(exits) != 0 {
		t.Error("a refused restart exited")
	}
}

// A scheduled restart exits through the seam in place when it was scheduled.
// A test's cleanup restores the real os.Exit as soon as the test returns, and
// a restart goroutine that read the seam only after that ended the test binary
// with "unexpected call to os.Exit(0) during test" (#4652).
func TestScheduleRestartUsesExitInPlaceWhenScheduled(t *testing.T) {
	exited := make(chan string, 2)
	t.Cleanup(SetRestartExitForTest(func(int) { exited <- "restored" }))
	restore := SetRestartExitForTest(func(int) { exited <- "scheduled" })

	if err := ScheduleRestart(); err != nil {
		t.Fatal(err)
	}
	restore()

	select {
	case got := <-exited:
		if got != "scheduled" {
			t.Fatalf("restart exited through the %s seam, want the one in place when it was scheduled", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("restart never exited")
	}
}

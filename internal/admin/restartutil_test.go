package admin

import (
	"errors"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/updateutil"
)

// Tests never run as the installed service, so SupervisedEnv decides.
func TestGetRestartStatus(t *testing.T) {
	cases := []struct {
		value string
		want  RestartReason
	}{
		{"1", RestartReasonNone},
		{"true", RestartReasonNone},
		{"", RestartReasonNotSupervised},
		{"0", RestartReasonNotSupervised},
		{"yes", RestartReasonNotSupervised},
	}
	for _, tc := range cases {
		t.Run(tc.value, func(t *testing.T) {
			t.Setenv(SupervisedEnv, tc.value)
			got := GetRestartStatus()
			if got.Reason != tc.want || got.Available != (tc.want == RestartReasonNone) {
				t.Errorf("GetStatus = %+v, want reason %q", got, tc.want)
			}
		})
	}
}

func TestRestart(t *testing.T) {
	exits := make(chan int, 2)
	t.Cleanup(updateutil.SetRestartExitForTest(func(code int) { exits <- code }))

	t.Setenv(SupervisedEnv, "")
	if err := Restart(); !errors.Is(err, ErrUnsupervised) {
		t.Fatalf("unsupervised Restart err = %v, want ErrUnsupervised", err)
	}

	t.Setenv(SupervisedEnv, "1")
	if err := Restart(); err != nil {
		t.Fatal(err)
	}
	if err := Restart(); !errors.Is(err, updateutil.ErrUpdateInProgress) {
		t.Fatalf("second Restart err = %v, want ErrUpdateInProgress", err)
	}
	if code := <-exits; code != 0 {
		t.Errorf("exit code = %d, want 0", code)
	}
	if len(exits) != 0 {
		t.Error("a refused restart exited")
	}
}

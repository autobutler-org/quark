package settingsutil_test

import (
	"errors"
	"os"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

func TestAutoUpdate_DefaultOffAndRoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	got := store.GetAutoUpdate()
	if got.Enabled || got.QuietHour != settingsutil.DefaultAutoUpdateQuietHour {
		t.Fatalf("default GetAutoUpdate = %+v; want disabled at hour %d", got, settingsutil.DefaultAutoUpdateQuietHour)
	}

	if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: 4}); err != nil {
		t.Fatalf("SetAutoUpdate: %v", err)
	}

	reloaded, _ := openTestStore(t, path)
	got = reloaded.GetAutoUpdate()
	if !got.Enabled || got.QuietHour != 4 {
		t.Errorf("reloaded GetAutoUpdate = %+v; want enabled at hour 4", got)
	}

	for _, badHour := range []int{-1, 24, 99} {
		if err := store.SetAutoUpdate(settingsutil.AutoUpdateSettings{Enabled: true, QuietHour: badHour}); !errors.Is(err, settingsutil.ErrInvalidQuietHour) {
			t.Errorf("SetAutoUpdate(hour=%d) err = %v; want ErrInvalidQuietHour", badHour, err)
		}
	}
}

func TestAutoUpdate_UnreadableFailsClosed(t *testing.T) {
	path := settingsFile(t)
	if err := os.WriteFile(path, []byte("{broken json"), 0o600); err != nil {
		t.Fatal(err)
	}
	store, _ := openTestStore(t, path)
	got := store.GetAutoUpdate()
	if got.Enabled || got.QuietHour != settingsutil.DefaultAutoUpdateQuietHour {
		t.Errorf("unreadable store GetAutoUpdate = %+v; want disabled at default hour", got)
	}
}

func TestAutoUpdateState_RoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)

	now := time.Date(2026, 12, 17, 3, 5, 0, 0, time.UTC)
	nextRetry := now.Add(48 * time.Hour)
	want := settingsutil.AutoUpdateState{
		LastCheckedAt:       &now,
		LastAttemptAt:       &now,
		LastOutcome:         "failed",
		LastError:           "Couldn't install the update right now.",
		ConsecutiveFailures: 2,
		NextRetryAt:         &nextRetry,
		LastScheduledDay:    "2026-12-17",
	}
	if err := store.SetAutoUpdateState(want); err != nil {
		t.Fatalf("SetAutoUpdateState: %v", err)
	}

	got := store.GetAutoUpdateState()
	if got.LastOutcome != want.LastOutcome || got.ConsecutiveFailures != 2 || got.LastScheduledDay != "2026-12-17" {
		t.Errorf("GetAutoUpdateState = %+v; want %+v", got, want)
	}
	if got.NextRetryAt == nil || !got.NextRetryAt.Equal(nextRetry) {
		t.Errorf("NextRetryAt = %v; want %v", got.NextRetryAt, nextRetry)
	}
}

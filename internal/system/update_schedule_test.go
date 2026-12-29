package system_test

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
)

// tick runs one scheduler Tick and fails the test unless it does want.
func (h *updateHarness) tick(t *testing.T, want system.TickAction) int64 {
	t.Helper()
	res, err := h.updater.Tick(t.Context())
	if err != nil || res.Action != want {
		t.Fatalf("Tick = %+v, %v; want %s", res, err, want)
	}
	return res.JobID
}

func (h *updateHarness) turnOn(t *testing.T, hour int, zone string) {
	t.Helper()
	var timeZone *string
	if zone != "" {
		timeZone = &zone
	}
	if _, err := h.updater.UpdateSettings(t.Context(), true, &hour, timeZone); err != nil {
		t.Fatalf("UpdateSettings: %v", err)
	}
}

func (h *updateHarness) wantRestarts(t *testing.T, restarts, downloads int) {
	t.Helper()
	if got := h.ota.rebootCount(); got != restarts {
		t.Errorf("device restarts = %d; want %d", got, restarts)
	}
	if got := h.ota.startCount(); got != downloads {
		t.Errorf("downloads = %d; want %d", got, downloads)
	}
}

func TestScheduledUpdate_DownloadsThenRestartsOnceADay(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	h.turnOn(t, 3, "UTC")
	h.ota.onStart = func() { h.ota.stage(t) }

	h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
	h.wantRestarts(t, 1, 1)
	h.tick(t, system.TickSkippedAlreadyRanToday)
	h.wantRestarts(t, 1, 1)
}

func TestScheduledUpdate_FinishesWaitingUpdateWithoutDownloading(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	h.turnOn(t, 3, "UTC")
	h.ota.stage(t)
	// A failed check must not hold back an update that is already downloaded.
	retryAt := h.nowVal.Add(48 * time.Hour)
	state := h.settings.GetAutoUpdateState()
	state.ConsecutiveFailures, state.NextRetryAt = 2, &retryAt
	if err := h.settings.SetAutoUpdateState(state); err != nil {
		t.Fatal(err)
	}

	h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
	h.wantRestarts(t, 1, 0)
}

func TestScheduledUpdate_ManualCheckNeverRestarts(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	h.turnOn(t, 3, "UTC")
	h.ota.onStart = func() { h.ota.stage(t) }

	jobID, err := h.updater.TriggerCheck(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	h.waitJobStatus(t, jobID, jobutil.StatusCompleted)
	h.wantRestarts(t, 0, 1)
}

// TestScheduledUpdate_BusyPostponesRestart checks both waits: an upload already
// running at the chosen hour, and one that starts during the download.
func TestScheduledUpdate_BusyPostponesRestart(t *testing.T) {
	for _, duringDownload := range []bool{false, true} {
		h := newUpdateHarness(t, func(p *system.AutoUpdaterParams) {
			// Every look at the clock takes a second, so the wait runs out.
			now := p.Now
			var looks atomic.Int64
			p.Now = func() time.Time {
				return now().Add(time.Duration(looks.Add(1)) * time.Second)
			}
		})
		h.startQueue(t)
		h.turnOn(t, 3, "UTC")
		downloads := 0
		if duringDownload {
			downloads = 1
			h.ota.onStart = func() {
				h.ota.stage(t)
				h.uploads.Store(1)
			}
		} else {
			h.ota.stage(t)
			h.uploads.Store(1)
		}

		h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
		h.wantRestarts(t, 0, downloads)
		if st := h.updater.Status(t.Context()); st.State != "staged" || !strings.Contains(st.Message, "tomorrow around 3:00 AM") {
			t.Errorf("status after postponing = %+v; want staged until tomorrow", st)
		}

		h.uploads.Store(0)
		h.setNow(h.nowVal.Add(24 * time.Hour))
		h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
		h.wantRestarts(t, 1, downloads)
	}
}

func TestScheduledUpdate_DoesNotRestart(t *testing.T) {
	t.Run("when turned off during the download", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.startQueue(t)
		h.turnOn(t, 3, "UTC")
		h.ota.onStart = func() {
			h.ota.stage(t)
			if _, err := h.updater.UpdateSettings(t.Context(), false, nil, nil); err != nil {
				t.Error(err)
			}
		}
		h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
		h.wantRestarts(t, 0, 1)
		h.tick(t, system.TickSkippedDisabled)
	})

	t.Run("when turned off before the run starts", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		jobID := h.tick(t, system.TickEnqueued)
		if _, err := h.updater.UpdateSettings(t.Context(), false, nil, nil); err != nil {
			t.Fatal(err)
		}
		h.startQueue(t)
		h.waitJobStatus(t, jobID, jobutil.StatusCompleted)
		h.wantRestarts(t, 0, 0)
	})

	t.Run("into a version that was undone", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.startQueue(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "failed-toplevel"), []byte(stagedToplevel+"\n"), 0o640); err != nil {
			t.Fatal(err)
		}
		h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
		h.wantRestarts(t, 0, 1)
	})

	t.Run("while a booted update is being checked", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		h.ota.booted = stagedToplevel
		h.tick(t, system.TickSkippedVerifying)
	})

	t.Run("again when the interrupted run starts over", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.startQueue(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusCompleted)
		params, err := json.Marshal(system.AutoUpdateJobParams{Trigger: "scheduled", QueuedAt: h.nowVal})
		if err != nil {
			t.Fatal(err)
		}
		if err := h.updater.JobHandler().Run(t.Context(), params, func(float64) {}); err != nil {
			t.Fatal(err)
		}
		h.wantRestarts(t, 1, 0)
	})

	t.Run("hours after the chosen one", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		jobID := h.tick(t, system.TickEnqueued)
		h.setNow(h.nowVal.Add(9 * time.Hour))
		h.startQueue(t)
		h.waitJobStatus(t, jobID, jobutil.StatusCompleted)
		h.wantRestarts(t, 0, 0)
	})

	t.Run("again the same day after a postponed run", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.turnOn(t, 3, "UTC")
		h.ota.stage(t)
		if _, err := h.queue.Cancel(t.Context(), jobutil.CancelParams{ID: h.tick(t, system.TickEnqueued)}); err != nil {
			t.Fatal(err)
		}
		h.tick(t, system.TickSkippedAlreadyRanToday)
	})
}

func TestScheduledUpdate_RefusedRestartKeepsTheUpdate(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	h.turnOn(t, 3, "UTC")
	h.ota.stage(t)
	h.ota.rebootErr = errors.New("access denied")

	h.waitJobStatus(t, h.tick(t, system.TickEnqueued), jobutil.StatusFailed)
	if st := h.updater.Status(t.Context()); st.State != "staged" || st.ConsecutiveFailures != 0 {
		t.Errorf("status after a refused restart = %+v; want staged without backoff", st)
	}
	h.tick(t, system.TickSkippedAlreadyRanToday)
}

// TestScheduledUpdate_TimeZones walks through a day in five-minute steps, as the server
// ticks, and checks the run starts once, at the chosen hour in the chosen zone.
func TestScheduledUpdate_TimeZones(t *testing.T) {
	tests := []struct {
		name string
		zone string
		hour int
		day  string // the UTC time the walk starts, 23 hours long
		want string // the UTC time the run starts
	}{
		{"no zone is UTC", "", 14, "2026-12-17T00:00:00Z", "2026-12-17T14:00:00Z"},
		{"Los Angeles in winter", "America/Los_Angeles", 14, "2026-12-17T08:00:00Z", "2026-12-17T22:00:00Z"},
		{"Los Angeles in summer", "America/Los_Angeles", 14, "2026-07-17T07:00:00Z", "2026-07-17T21:00:00Z"},
		{"an hour the clocks skip", "America/Los_Angeles", 2, "2027-03-14T08:00:00Z", "2027-03-14T10:00:00Z"},
		{"an hour the clocks repeat", "America/Los_Angeles", 1, "2026-11-01T07:00:00Z", "2026-11-01T08:00:00Z"},
		{"the hour after a repeated one", "America/Los_Angeles", 2, "2026-11-01T07:00:00Z", "2026-11-01T10:00:00Z"},
		{"a skipped midnight", "Africa/Cairo", 0, "2026-04-23T21:00:00Z", "2026-04-23T22:00:00Z"},
		{"a half-hour zone", "Asia/Tehran", 3, "2026-12-16T20:30:00Z", "2026-12-16T23:30:00Z"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			h := newUpdateHarness(t)
			h.startQueue(t)
			h.turnOn(t, tt.hour, tt.zone)
			h.ota.stage(t)
			start, err := time.Parse(time.RFC3339, tt.day)
			if err != nil {
				t.Fatal(err)
			}
			var runs []string
			for at := start; at.Before(start.Add(23 * time.Hour)); at = at.Add(5 * time.Minute) {
				h.setNow(at)
				res, err := h.updater.Tick(t.Context())
				if err != nil {
					t.Fatal(err)
				}
				if res.Action == system.TickEnqueued {
					h.waitJobStatus(t, res.JobID, jobutil.StatusCompleted)
					// The next process after the restart, which has no memory of it.
					h.ota.stage(t)
					runs = append(runs, at.Format(time.RFC3339))
				}
			}
			if len(runs) != 1 || runs[0] != tt.want {
				t.Errorf("runs = %v; want one at %s", runs, tt.want)
			}
		})
	}
}

func TestUpdatesHTTP_TimeZone(t *testing.T) {
	h := newUpdateHarness(t)
	put := func(body string, wantCode int) system.UpdateStatusResponse {
		t.Helper()
		w := testkit.DoJSON(h.engine, http.MethodPut, "/api/v1/updates/settings", []byte(body))
		if w.Code != wantCode {
			t.Fatalf("PUT %s = %d: %s; want %d", body, w.Code, w.Body.String(), wantCode)
		}
		var st system.UpdateStatusResponse
		if wantCode == http.StatusOK {
			if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
				t.Fatal(err)
			}
		}
		return st
	}

	if st := put(`{"enabled":true,"quietHour":14}`, http.StatusOK); st.TimeZone != "" || !strings.Contains(st.Message, "2:00 PM UTC") {
		t.Errorf("status with no zone = %+v; want the hour named as UTC", st)
	}
	if st := put(`{"enabled":true,"timeZone":"America/Los_Angeles"}`, http.StatusOK); st.TimeZone != "America/Los_Angeles" || st.QuietHour != 14 || strings.Contains(st.Message, "UTC") {
		t.Errorf("status with a zone = %+v; want 14 in Los Angeles", st)
	}
	for _, zone := range []string{"", "Local", "Mars/Olympus"} {
		put(`{"enabled":true,"timeZone":"`+zone+`"}`, http.StatusBadRequest)
	}
	if st := put(`{"enabled":false}`, http.StatusOK); st.TimeZone != "America/Los_Angeles" {
		t.Errorf("status after an update with no zone = %+v; want the zone kept", st)
	}
}

func TestUpdatesStatus_StagedSaysWhenTheDeviceRestarts(t *testing.T) {
	h := newUpdateHarness(t) // 3:15 AM UTC is 7:15 PM in Los Angeles
	h.ota.stage(t)
	for hour, want := range map[int]string{
		21: "today around 9:00 PM",
		19: "today around 7:00 PM",
		14: "tomorrow around 2:00 PM",
	} {
		h.turnOn(t, hour, "America/Los_Angeles")
		msg := h.updater.Status(t.Context()).Message
		if !strings.Contains(msg, "Version 1.2.0 is ready") || !strings.Contains(msg, want) {
			t.Errorf("staged message = %q; want it to say %q", msg, want)
		}
		assertNoJargon(t, "scheduled", msg)
	}
}

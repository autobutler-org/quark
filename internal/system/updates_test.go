// cspell:ignore dbus narinfo polkit toplevel

package system_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

type fakeOTA struct {
	mu          sync.Mutex
	unavailable system.Reason
	unitStatus  system.OTAUnitStatus
	unitErr     error
	startErr    error
	starts      int
	stops       int
	rebootErr   error
	reboots     int
	onStart     func()
	statusHook  func() (system.OTAUnitStatus, error)
	stateDir    string
}

func newFakeOTA(t *testing.T) *fakeOTA {
	t.Helper()
	return &fakeOTA{
		unavailable: system.ReasonNone,
		unitStatus:  system.OTAUnitStatus{Loaded: true, Active: false, ActiveState: "inactive", Result: "success"},
		stateDir:    t.TempDir(),
	}
}

func (f *fakeOTA) system() system.OTASystem {
	return system.OTASystem{
		Unavailable: func(context.Context) system.Reason {
			f.mu.Lock()
			defer f.mu.Unlock()
			return f.unavailable
		},
		UnitStatus: func(context.Context) (system.OTAUnitStatus, error) {
			f.mu.Lock()
			hook := f.statusHook
			st, err := f.unitStatus, f.unitErr
			f.mu.Unlock()
			if hook != nil {
				return hook()
			}
			return st, err
		},
		StartUpdate: func(context.Context) error {
			f.mu.Lock()
			f.starts++
			err := f.startErr
			hook := f.onStart
			f.mu.Unlock()
			if err != nil {
				return err
			}
			if hook != nil {
				hook()
			}
			return nil
		},
		StopUpdate: func(context.Context) error {
			f.mu.Lock()
			f.stops++
			f.unitStatus.Active = false
			f.mu.Unlock()
			return nil
		},
		RebootDevice: func(context.Context) error {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.reboots++
			return f.rebootErr
		},
		StateDir: f.stateDir,
	}
}

func (f *fakeOTA) rebootCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.reboots
}

func (f *fakeOTA) startCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.starts
}

func (f *fakeOTA) stopCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.stops
}

type updateHarness struct {
	ota      *fakeOTA
	settings *settingsutil.Store
	queue    *jobutil.Queue
	bus      *eventbus.Bus
	updater  *system.AutoUpdater
	engine   *gin.Engine
	nowMu    sync.Mutex
	nowVal   time.Time
	uploads  atomic.Int64
	busyJobs atomic.Bool
}

func newUpdateHarness(t *testing.T, opts ...func(*system.AutoUpdaterParams)) *updateHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	settings := settingsutil.NewStore(database.Queries)
	bus := eventbus.New()
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})
	ota := newFakeOTA(t)

	h := &updateHarness{
		ota:      ota,
		settings: settings,
		queue:    queue,
		bus:      bus,
		nowVal:   time.Date(2026, 12, 17, 3, 15, 0, 0, time.Local),
	}

	params := system.AutoUpdaterParams{
		Settings:  settings,
		JobQueue:  queue,
		EventBus:  bus,
		OTASystem: ota.system(),
		ActiveUploads: func() int {
			return int(h.uploads.Load())
		},
		HasActiveJobs: func(ctx context.Context) (bool, error) {
			if h.busyJobs.Load() {
				return true, nil
			}
			return queue.HasActiveOtherJobs(ctx, system.AutoUpdateKind)
		},
		Now: func() time.Time {
			h.nowMu.Lock()
			defer h.nowMu.Unlock()
			return h.nowVal
		},
		BusyWaitMax:      80 * time.Millisecond,
		BusyPollInterval: 10 * time.Millisecond,
		UnitWaitMax:      100 * time.Millisecond,
		UnitPollInterval: 10 * time.Millisecond,
	}
	for _, opt := range opts {
		opt(&params)
	}
	h.updater = system.NewAutoUpdater(params)
	queue.Register(jobutil.RegisterParams{
		Kind:    system.AutoUpdateKind,
		Handler: h.updater.JobHandler(),
	})
	h.engine = testkit.NewTestEngine(testkit.WithRouter(system.NewUpdatesRouter(system.UpdatesDeps{
		Updater: h.updater,
	})))
	return h
}

func (h *updateHarness) startQueue(t *testing.T) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		h.queue.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})
}

func (h *updateHarness) setNow(ts time.Time) {
	h.nowMu.Lock()
	h.nowVal = ts
	h.nowMu.Unlock()
}

// waitLimit bounds a wait for the update job, which writes to the database many
// times first, on a CI runner busy with other packages' tests (#5401). A wait
// ends as soon as what it is for happens, so only a failing test takes this long.
const waitLimit = 15 * time.Second

func (h *updateHarness) waitJobStatus(t *testing.T, id int64, want ...jobutil.Status) jobutil.Job {
	t.Helper()
	deadline := time.Now().Add(waitLimit)
	for time.Now().Before(deadline) {
		res, err := h.queue.Get(context.Background(), jobutil.GetParams{ID: id})
		if err != nil {
			t.Fatalf("get job %d: %v", id, err)
		}
		for _, s := range want {
			if res.Job.Status == s {
				return res.Job
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	res, _ := h.queue.Get(context.Background(), jobutil.GetParams{ID: id})
	t.Fatalf("job %d stayed in status %q; want one of %v", id, res.Job.Status, want)
	return jobutil.Job{}
}

// waitStatusEvent returns the first auto_update_status_changed event with state.
func waitStatusEvent(t *testing.T, events <-chan eventbus.Event, state string) eventbus.AutoUpdateStatusChanged {
	t.Helper()
	deadline := time.After(waitLimit)
	for {
		select {
		case evt := <-events:
			if data, ok := evt.Data.(eventbus.AutoUpdateStatusChanged); ok && data.State == state {
				return data
			}
		case <-deadline:
			t.Fatalf("timed out waiting for auto_update_status_changed (%s) event", state)
		}
	}
}

// TestAutoUpdate_SettingHasRealReader pins #3113's requirement that the stored
// automatic-update setting is read by the scheduler: disabled never runs,
// enabled outside the quiet hour never runs, and enabled inside the quiet hour
// queues and runs the update at most once per day.
func TestAutoUpdate_SettingHasRealReader(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	ctx := context.Background()

	// Default is off -> Tick does nothing.
	res, err := h.updater.Tick(ctx)
	if err != nil || res.Action != system.TickSkippedDisabled {
		t.Fatalf("Tick (disabled) = %+v, %v; want %s", res, err, system.TickSkippedDisabled)
	}
	if h.ota.startCount() != 0 {
		t.Fatalf("StartUpdate called %d times while disabled; want 0", h.ota.startCount())
	}

	// Turn on for quiet hour 4, while clock is 3:15 -> outside quiet hour.
	if _, err := h.updater.UpdateSettings(ctx, true, new(4)); err != nil {
		t.Fatalf("UpdateSettings: %v", err)
	}
	res, err = h.updater.Tick(ctx)
	if err != nil || res.Action != system.TickSkippedOutsideQuietHour {
		t.Fatalf("Tick (outside quiet hour) = %+v, %v; want %s", res, err, system.TickSkippedOutsideQuietHour)
	}

	// Advance clock into quiet hour 4 -> scheduler reads the setting and runs.
	h.setNow(time.Date(2026, 12, 17, 4, 10, 0, 0, time.Local))
	h.ota.onStart = func() {
		raw := `{"previous_toplevel":"/nix/store/aaa-nixos-system-v1","target_toplevel":"/nix/store/bbb-nixos-system-v2","target_version":"1.2.0"}`
		_ = os.WriteFile(filepath.Join(h.ota.stateDir, "pending.json"), []byte(raw), 0o640)
	}

	events, unsub := h.bus.Subscribe("test-reader")
	defer unsub()

	res, err = h.updater.Tick(ctx)
	if err != nil || res.Action != system.TickEnqueued || res.JobID == 0 {
		t.Fatalf("Tick (in quiet hour) = %+v, %v; want enqueued job", res, err)
	}
	job := h.waitJobStatus(t, res.JobID, jobutil.StatusCompleted)
	if h.ota.startCount() != 1 {
		t.Fatalf("StartUpdate calls = %d; want 1", h.ota.startCount())
	}
	if job.Kind != system.AutoUpdateKind {
		t.Errorf("job.Kind = %q; want %q", job.Kind, system.AutoUpdateKind)
	}

	// Second tick the same day skips because today's run already completed.
	res, err = h.updater.Tick(ctx)
	if err != nil || res.Action != system.TickSkippedAlreadyRanToday {
		t.Fatalf("second Tick same day = %+v, %v; want %s", res, err, system.TickSkippedAlreadyRanToday)
	}

	// Next day with pending.json still present skips until reboot clears it.
	h.setNow(time.Date(2026, 12, 18, 4, 10, 0, 0, time.Local))
	res, err = h.updater.Tick(ctx)
	if err != nil || res.Action != system.TickSkippedAlreadyStaged {
		t.Fatalf("next-day Tick with pending.json = %+v, %v; want %s", res, err, system.TickSkippedAlreadyStaged)
	}

	// Confirm an auto_update_status_changed event with staged state was published.
	if data := waitStatusEvent(t, events, "staged"); data.Version != "1.2.0" {
		t.Errorf("staged event version = %q; want 1.2.0", data.Version)
	}
}

// TestAutoUpdate_DefersWhileUploadRunsThenProceeds checks that an active upload
// pauses the update and lets it proceed as soon as the upload finishes.
func TestAutoUpdate_DefersWhileUploadRunsThenProceeds(t *testing.T) {
	checks := make(chan struct{}, 3)
	h := newUpdateHarness(t, func(p *system.AutoUpdaterParams) {
		uploads := p.ActiveUploads
		p.ActiveUploads = func() int {
			select {
			case checks <- struct{}{}:
			default:
			}
			return uploads()
		}
		p.BusyWaitMax = 500 * time.Millisecond
		p.BusyPollInterval = 10 * time.Millisecond
	})
	h.startQueue(t)
	h.uploads.Store(1)

	events, unsub := h.bus.Subscribe("test-defer-upload")
	defer unsub()

	jobID, err := h.updater.TriggerCheck(context.Background())
	if err != nil {
		t.Fatalf("TriggerCheck: %v", err)
	}

	// Wait for the deferred event while upload is still active.
	waitStatusEvent(t, events, "deferred")
	// The first check deferred the update; two more show it is still waiting.
	for range 3 {
		select {
		case <-checks:
		case <-time.After(waitLimit):
			t.Fatal("update stopped waiting while the upload was active")
		}
	}
	if h.ota.startCount() != 0 {
		t.Fatalf("StartUpdate called while upload was active")
	}

	// Finish the upload; the update job should now run to completion.
	h.uploads.Store(0)
	h.waitJobStatus(t, jobID, jobutil.StatusCompleted)
	if h.ota.startCount() != 1 {
		t.Fatalf("StartUpdate calls after upload finished = %d; want 1", h.ota.startCount())
	}
}

// TestAutoUpdate_DefersPastBoundedWaitWithoutFailureBackoff verifies that a
// long-running backup or conversion causes the update to defer cleanly after
// BusyWaitMax without starting the update or triggering failure backoff.
func TestAutoUpdate_DefersPastBoundedWaitWithoutFailureBackoff(t *testing.T) {
	h := newUpdateHarness(t, func(p *system.AutoUpdaterParams) {
		p.BusyWaitMax = 40 * time.Millisecond
		p.BusyPollInterval = 10 * time.Millisecond
		p.Now = time.Now // real wall clock so deadline advances during wait
	})
	h.startQueue(t)

	// Enqueue an unrelated running job (simulating a backup or video conversion).
	started := make(chan struct{})
	release := make(chan struct{})
	h.queue.Register(jobutil.RegisterParams{
		Kind: "snapshot-backup",
		Handler: jobutil.Handler{
			Run: func(ctx context.Context, _ json.RawMessage, _ func(float64)) error {
				close(started)
				select {
				case <-release:
					return nil
				case <-ctx.Done():
					return ctx.Err()
				}
			},
		},
	})
	backupJob, err := h.queue.Enqueue(context.Background(), jobutil.EnqueueParams{
		Kind: "snapshot-backup", Name: "Backup", Params: map[string]string{},
	})
	if err != nil {
		t.Fatalf("enqueue backup: %v", err)
	}
	<-started
	defer func() {
		close(release)
		h.waitJobStatus(t, backupJob.Job.ID, jobutil.StatusCompleted)
	}()

	jobID, err := h.updater.TriggerCheck(context.Background())
	if err != nil {
		t.Fatalf("TriggerCheck: %v", err)
	}
	h.waitJobStatus(t, jobID, jobutil.StatusCompleted)

	if h.ota.startCount() != 0 {
		t.Fatalf("StartUpdate called %d times while backup was running; want 0", h.ota.startCount())
	}
	st := h.updater.Status(context.Background())
	if st.State != "deferred" {
		t.Errorf("State = %q; want deferred", st.State)
	}
	if st.ConsecutiveFailures != 0 || st.NextRetryAt != "" {
		t.Errorf("busy deferral set failure backoff: failures=%d nextRetryAt=%q", st.ConsecutiveFailures, st.NextRetryAt)
	}
}

// TestAutoUpdate_FailureBackoffAndRecovery tests corrupt download / failed
// verification exit codes, exponential backoff (24h, 48h, 96h, 7d cap),
// skipping scheduled ticks during backoff, and clearing backoff on recovery.
func TestAutoUpdate_FailureBackoffAndRecovery(t *testing.T) {
	h := newUpdateHarness(t)
	h.startQueue(t)
	ctx := context.Background()

	if _, err := h.updater.UpdateSettings(ctx, true, new(3)); err != nil {
		t.Fatalf("UpdateSettings: %v", err)
	}

	// Simulate corrupt download / tampered signature causing quark-ota-update.service to fail.
	h.ota.unitStatus = system.OTAUnitStatus{
		Loaded:      true,
		Active:      false,
		ActiveState: "failed",
		Result:      "exit-code",
	}

	wantWaits := []time.Duration{
		24 * time.Hour,
		48 * time.Hour,
		96 * time.Hour,
		7 * 24 * time.Hour,
		7 * 24 * time.Hour,
	}

	base := time.Date(2026, 12, 17, 3, 0, 0, 0, time.Local)
	for i, wantDur := range wantWaits {
		h.setNow(base)
		jobID, err := h.updater.TriggerCheck(ctx)
		if err != nil {
			t.Fatalf("attempt %d TriggerCheck: %v", i+1, err)
		}
		h.waitJobStatus(t, jobID, jobutil.StatusFailed)

		st := h.updater.Status(ctx)
		if st.State != "failed" {
			t.Errorf("attempt %d State = %q; want failed", i+1, st.State)
		}
		if st.ConsecutiveFailures != i+1 {
			t.Errorf("attempt %d ConsecutiveFailures = %d; want %d", i+1, st.ConsecutiveFailures, i+1)
		}
		wantRetry := base.Add(wantDur).UTC().Format(time.RFC3339)
		if st.NextRetryAt != wantRetry {
			t.Errorf("attempt %d NextRetryAt = %q; want %q", i+1, st.NextRetryAt, wantRetry)
		}

		// Scheduled tick before NextRetryAt must back off.
		h.setNow(base.Add(wantDur - time.Hour))
		// Keep inside quiet hour on the previous day when wantDur >= 24h.
		if wantDur >= 48*time.Hour {
			h.setNow(base.Add(24 * time.Hour))
			res, err := h.updater.Tick(ctx)
			if err != nil || res.Action != system.TickSkippedBackoff {
				t.Errorf("attempt %d Tick during backoff = %+v, %v; want %s", i+1, res, err, system.TickSkippedBackoff)
			}
		}

		base = base.Add(wantDur)
	}

	// Now simulate recovery: unit succeeds and clears backoff.
	h.setNow(base)
	h.ota.mu.Lock()
	h.ota.unitStatus = system.OTAUnitStatus{Loaded: true, Active: false, ActiveState: "inactive", Result: "success"}
	h.ota.mu.Unlock()

	jobID, err := h.updater.TriggerCheck(ctx)
	if err != nil {
		t.Fatalf("recovery TriggerCheck: %v", err)
	}
	h.waitJobStatus(t, jobID, jobutil.StatusCompleted)

	st := h.updater.Status(ctx)
	if st.State != "up_to_date" || st.ConsecutiveFailures != 0 || st.NextRetryAt != "" {
		t.Errorf("post-recovery Status = %+v; want up_to_date with cleared backoff", st)
	}
}

// TestAutoUpdate_FailurePaths covers StartUpdate D-Bus errors, hung unit
// timeout with StopUpdate, job cancellation, corrupt state files, and
// post-boot rollback reporting.
func TestAutoUpdate_FailurePaths(t *testing.T) {
	t.Run("dbus start error records backoff", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.startQueue(t)
		h.ota.startErr = errors.New("polkit denied")

		jobID, err := h.updater.TriggerCheck(context.Background())
		if err != nil {
			t.Fatalf("TriggerCheck: %v", err)
		}
		h.waitJobStatus(t, jobID, jobutil.StatusFailed)
		st := h.updater.Status(context.Background())
		if st.State != "failed" || st.ConsecutiveFailures != 1 {
			t.Errorf("Status after start error = %+v; want failed with 1 failure", st)
		}
	})

	t.Run("hung unit times out and calls StopUpdate", func(t *testing.T) {
		h := newUpdateHarness(t, func(p *system.AutoUpdaterParams) {
			p.UnitWaitMax = 40 * time.Millisecond
			p.UnitPollInterval = 10 * time.Millisecond
			p.Now = time.Now
		})
		h.startQueue(t)
		h.ota.onStart = func() {
			h.ota.mu.Lock()
			h.ota.unitStatus = system.OTAUnitStatus{Loaded: true, Active: true, ActiveState: "activating"}
			h.ota.mu.Unlock()
		}

		jobID, err := h.updater.TriggerCheck(context.Background())
		if err != nil {
			t.Fatalf("TriggerCheck: %v", err)
		}
		h.waitJobStatus(t, jobID, jobutil.StatusFailed)
		if h.ota.stopCount() == 0 {
			t.Error("expected StopUpdate to be called on hung unit timeout")
		}
		st := h.updater.Status(context.Background())
		if st.State != "failed" || !strings.Contains(st.Message, "took too long") {
			t.Errorf("Status after timeout = %+v; want failed with plain timeout wording", st)
		}
	})

	t.Run("job cancellation stops running unit", func(t *testing.T) {
		h := newUpdateHarness(t, func(p *system.AutoUpdaterParams) {
			p.UnitWaitMax = 5 * time.Second
			p.UnitPollInterval = 10 * time.Millisecond
		})
		h.startQueue(t)
		started := make(chan struct{})
		h.ota.onStart = func() {
			h.ota.mu.Lock()
			h.ota.unitStatus = system.OTAUnitStatus{Loaded: true, Active: true, ActiveState: "activating"}
			h.ota.mu.Unlock()
			close(started)
		}

		jobID, err := h.updater.TriggerCheck(context.Background())
		if err != nil {
			t.Fatalf("TriggerCheck: %v", err)
		}
		<-started
		if _, err := h.queue.Cancel(context.Background(), jobutil.CancelParams{ID: jobID}); err != nil {
			t.Fatalf("Cancel: %v", err)
		}
		h.waitJobStatus(t, jobID, jobutil.StatusCanceled)
		deadline := time.Now().Add(time.Second)
		for h.ota.stopCount() == 0 && time.Now().Before(deadline) {
			time.Sleep(10 * time.Millisecond)
		}
		if h.ota.stopCount() == 0 {
			t.Error("expected StopUpdate to be called when job is canceled")
		}
	})

	t.Run("corrupt state files do not crash status", func(t *testing.T) {
		h := newUpdateHarness(t)
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "pending.json"), []byte("{truncated"), 0o640); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "last-good.json"), []byte("not json"), 0o640); err != nil {
			t.Fatal(err)
		}
		st := h.updater.Status(context.Background())
		if !st.Available || st.State != "idle" {
			t.Errorf("Status with corrupt files = %+v; want available idle without crashing", st)
		}
	})

	t.Run("failed-toplevel reports rolled_back", func(t *testing.T) {
		h := newUpdateHarness(t)
		h.startQueue(t)
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "failed-toplevel"), []byte("/nix/store/bad-nixos-system-v2\n"), 0o640); err != nil {
			t.Fatal(err)
		}
		st := h.updater.Status(context.Background())
		if !st.RolledBack || st.State != "rolled_back" {
			t.Errorf("Status with failed-toplevel = %+v; want rolled_back", st)
		}

		// Running a check while the failed release is skipped completes and keeps rolled_back.
		jobID, err := h.updater.TriggerCheck(context.Background())
		if err != nil {
			t.Fatalf("TriggerCheck: %v", err)
		}
		h.waitJobStatus(t, jobID, jobutil.StatusCompleted)
		st = h.updater.Status(context.Background())
		if !st.RolledBack || st.State != "rolled_back" {
			t.Errorf("Status after skipping failed release = %+v; want rolled_back", st)
		}
	})
}

// TestUpdatesHTTP_RoutesAndPlainWording exercises GET /updates/status,
// PUT /updates/settings, and POST /updates/check, including unavailable hosts,
// validation errors, duplicate-run conflicts, and plain non-technical wording.
func TestUpdatesHTTP_RoutesAndPlainWording(t *testing.T) {
	h := newUpdateHarness(t)

	// GET /updates/status returns 200 with defaults.
	w := testkit.DoJSON(h.engine, http.MethodGet, "/api/v1/updates/status", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /updates/status = %d: %s", w.Code, w.Body.String())
	}
	var st system.UpdateStatusResponse
	if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode status: %v", err)
	}
	if !st.Available || st.Enabled || st.QuietHour != 3 || st.State != "idle" {
		t.Errorf("initial status = %+v; want available, disabled, quietHour=3, idle", st)
	}
	assertNoJargon(t, "idle-off", st.Message)

	// PUT /updates/settings rejects invalid quietHour and missing enabled.
	if w := testkit.DoJSON(h.engine, http.MethodPut, "/api/v1/updates/settings", []byte(`{"enabled":true,"quietHour":25}`)); w.Code != http.StatusBadRequest {
		t.Errorf("PUT invalid quietHour = %d; want 400", w.Code)
	}
	if w := testkit.DoJSON(h.engine, http.MethodPut, "/api/v1/updates/settings", []byte(`{"quietHour":4}`)); w.Code != http.StatusBadRequest {
		t.Errorf("PUT missing enabled = %d; want 400", w.Code)
	}

	// PUT /updates/settings persists and publishes auto_update_settings_changed.
	events, unsub := h.bus.Subscribe("test-http-settings")
	defer unsub()

	w = testkit.DoJSON(h.engine, http.MethodPut, "/api/v1/updates/settings", []byte(`{"enabled":true,"quietHour":22}`))
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /updates/settings = %d: %s", w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode updated status: %v", err)
	}
	if !st.Enabled || st.QuietHour != 22 {
		t.Errorf("updated status = %+v; want enabled=true quietHour=22", st)
	}
	assertNoJargon(t, "idle-on", st.Message)

	select {
	case evt := <-events:
		changed, ok := evt.Data.(eventbus.AutoUpdateSettingsChanged)
		if evt.Kind != eventbus.EventAutoUpdateSettingsChanged || !ok || !changed.Enabled || changed.QuietHour != 22 {
			t.Errorf("event = %+v; want auto_update_settings_changed(true, 22)", evt)
		}
	case <-time.After(time.Second):
		t.Fatal("timed out waiting for auto_update_settings_changed event")
	}

	// POST /updates/check returns 202 and refuses overlapping requests with 409.
	w = testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/updates/check", nil)
	if w.Code != http.StatusAccepted {
		t.Fatalf("POST /updates/check = %d: %s", w.Code, w.Body.String())
	}
	if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/updates/check", nil); w.Code != http.StatusConflict {
		t.Errorf("overlapping POST /updates/check = %d; want 409", w.Code)
	}

	// Unavailable host: GET returns 200 (available=false), mutations return 409.
	h.ota.mu.Lock()
	h.ota.unavailable = system.ReasonOTANotConfigured
	h.ota.mu.Unlock()

	w = testkit.DoJSON(h.engine, http.MethodGet, "/api/v1/updates/status", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("unavailable GET /updates/status = %d", w.Code)
	}
	if err := json.Unmarshal(w.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode unavailable status: %v", err)
	}
	if st.Available || st.Reason != string(system.ReasonOTANotConfigured) || st.State != "unavailable" {
		t.Errorf("unavailable status = %+v; want unavailable/%s", st, system.ReasonOTANotConfigured)
	}
	assertNoJargon(t, "unavailable", st.Message)

	if w := testkit.DoJSON(h.engine, http.MethodPut, "/api/v1/updates/settings", []byte(`{"enabled":true}`)); w.Code != http.StatusConflict {
		t.Errorf("unavailable PUT /updates/settings = %d; want 409", w.Code)
	}
	if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/updates/check", nil); w.Code != http.StatusConflict {
		t.Errorf("unavailable POST /updates/check = %d; want 409", w.Code)
	}
}

// TestUpdatesHTTP_RestartDevice pins when POST /updates/restart-device may
// reboot the device: only with an update staged, and never mid-update (#5276).
func TestUpdatesHTTP_RestartDevice(t *testing.T) {
	const path = "/api/v1/updates/restart-device"
	stage := func(t *testing.T, h *updateHarness) {
		t.Helper()
		pending := []byte(`{"previous_toplevel":"/nix/store/old","target_toplevel":"/nix/store/new","target_version":"0.43.0"}`)
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "pending.json"), pending, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	tests := []struct {
		name        string
		setup       func(t *testing.T, h *updateHarness)
		wantCode    int
		wantReboots int
	}{
		{"staged update", stage, http.StatusAccepted, 1},
		{"nothing staged", func(*testing.T, *updateHarness) {}, http.StatusConflict, 0},
		{"updates unavailable", func(t *testing.T, h *updateHarness) {
			stage(t, h)
			h.ota.unavailable = system.ReasonOTANotConfigured
		}, http.StatusConflict, 0},
		{"update service running", func(t *testing.T, h *updateHarness) {
			stage(t, h)
			h.ota.unitStatus.Active = true
		}, http.StatusConflict, 0},
		{"update check queued", func(t *testing.T, h *updateHarness) {
			stage(t, h)
			if _, err := h.updater.TriggerCheck(t.Context()); err != nil {
				t.Fatal(err)
			}
		}, http.StatusConflict, 0},
		{"device refuses", func(t *testing.T, h *updateHarness) {
			stage(t, h)
			h.ota.rebootErr = errors.New("access denied")
		}, http.StatusInternalServerError, 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			h := newUpdateHarness(t)
			tt.setup(t, h)
			w := testkit.DoJSON(h.engine, http.MethodPost, path, nil)
			if w.Code != tt.wantCode {
				t.Errorf("POST %s = %d: %s; want %d", path, w.Code, w.Body.String(), tt.wantCode)
			}
			if got := h.ota.rebootCount(); got != tt.wantReboots {
				t.Errorf("reboots = %d; want %d", got, tt.wantReboots)
			}
		})
	}
}

// TestUpdatesStatus_StagedSaysTheDeviceRestarts pins that a staged update
// names the device, since restarting Quark alone does not finish it (#5276).
func TestUpdatesStatus_StagedSaysTheDeviceRestarts(t *testing.T) {
	for _, version := range []string{"", "0.43.0"} {
		h := newUpdateHarness(t)
		pending := []byte(`{"target_version":"` + version + `"}`)
		if err := os.WriteFile(filepath.Join(h.ota.stateDir, "pending.json"), pending, 0o600); err != nil {
			t.Fatal(err)
		}
		msg := h.updater.Status(t.Context()).Message
		if !strings.Contains(msg, "when the device restarts") {
			t.Errorf("staged message for version %q = %q; want it to name the device restart", version, msg)
		}
		assertNoJargon(t, "staged", msg)
	}
}

func TestUploadSessionStore_ActiveCountTracksDirectUploads(t *testing.T) {
	store := files.NewSessionStore(files.NewSessionStoreParams{StagingDir: t.TempDir()})
	if store.ActiveCount() != 0 {
		t.Fatalf("initial ActiveCount = %d; want 0", store.ActiveCount())
	}
	done := store.BeginDirectUpload()
	if store.ActiveCount() != 1 {
		t.Fatalf("ActiveCount during upload = %d; want 1", store.ActiveCount())
	}
	done()
	done() // idempotent
	if store.ActiveCount() != 0 {
		t.Fatalf("ActiveCount after upload = %d; want 0", store.ActiveCount())
	}
}

func assertNoJargon(t *testing.T, label, msg string) {
	t.Helper()
	lower := strings.ToLower(msg)
	for _, term := range []string{"toplevel", "closure", "systemd", "dbus", "d-bus", "polkit", "nixos", "backoff", "exit-code", "narinfo"} {
		if strings.Contains(lower, term) {
			t.Errorf("%s message %q contains technical jargon %q", label, msg, term)
		}
	}
}

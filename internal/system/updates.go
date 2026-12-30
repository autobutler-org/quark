// cspell:ignore dbus polkit toplevel

package system

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
	"github.com/gin-gonic/gin"
)

const (
	// AutoUpdateKind is the jobutil kind for scheduled and admin-triggered OTA
	// update checks (#3113).
	AutoUpdateKind = "auto-update"

	// DefaultOTAStateDir is where NixOS's quark-ota-update and
	// quark-ota-healthcheck services write their JSON state files.
	DefaultOTAStateDir = "/var/lib/quark/ota"

	// OTAUnitName is the systemd oneshot unit that fetches, verifies, and stages
	// signed NixOS OTA updates.
	OTAUnitName = "quark-ota-update.service"

	// ReasonOTANotConfigured means systemd is running, but quark-ota-update.service
	// is not installed on this device (for example Docker or local dev).
	ReasonOTANotConfigured Reason = "ota_not_configured"

	// DefaultAutoUpdateBusyWaitMax bounds how long an update run waits for
	// active uploads, backups, or conversions to finish before deferring to the
	// next quiet hour.
	DefaultAutoUpdateBusyWaitMax = 30 * time.Minute

	// DefaultAutoUpdateBusyPollInterval is how often an update run re-checks
	// whether uploads or background jobs are still active.
	DefaultAutoUpdateBusyPollInterval = 30 * time.Second

	// DefaultAutoUpdateUnitWaitMax bounds how long Quark waits for
	// quark-ota-update.service to finish once started.
	DefaultAutoUpdateUnitWaitMax = 30 * time.Minute

	// DefaultAutoUpdateUnitPollInterval is how often Quark checks
	// quark-ota-update.service status while an update is running.
	DefaultAutoUpdateUnitPollInterval = 2 * time.Second

	// maxOTAStateFileBytes bounds host state file reads under /var/lib/quark/ota.
	maxOTAStateFileBytes = 64 * 1024
)

// Plain-language status messages written for non-technical users.
const (
	msgUpdatesUnavailable = "Automatic updates aren't available on this device."
	msgUpdatesOff         = "Automatic updates are turned off."
	msgCheckingUpdates    = "Checking for updates..."
	msgUpToDate           = "Quark is up to date."
	msgUpdateReadyGeneric = "A new update is ready and will finish installing when the device restarts."
	msgRolledBack         = "The last update didn't start properly, so Quark went back to the previous version and kept your files safe."
	msgUpdateFailed       = "Couldn't install the update right now. Your files are safe, and Quark will try again later."
	msgUpdateTimedOut     = "The update took too long to finish. Your files are safe, and Quark will try again later."
	msgDeferredNextWindow = "Quark was busy with uploads or other tasks, so the update will try again at the next quiet hour."
	msgRestartFailed      = "Couldn't restart the device to finish the update. Quark will try again at the next quiet hour."
)

var (
	// ErrUpdatesUnavailable is returned when automatic updates cannot be managed
	// on this device.
	ErrUpdatesUnavailable error = serverutil.NewHttpError(http.StatusConflict, msgUpdatesUnavailable)
	// ErrUpdateAlreadyRunning is returned when an update check is already queued
	// or running.
	ErrUpdateAlreadyRunning error = serverutil.NewHttpError(http.StatusConflict, "Quark is already checking for updates.")
	// ErrNoUpdateToFinish is returned when a device restart is requested with no
	// downloaded update waiting for one.
	ErrNoUpdateToFinish error = serverutil.NewHttpError(http.StatusConflict, "There's no update waiting for a restart.")
	// ErrDeviceRestarting is returned when the device has already accepted a
	// restart and is on its way down.
	ErrDeviceRestarting error = serverutil.NewHttpError(http.StatusConflict, "A restart is already in progress.")
	// ErrInvalidQuietHour is returned when quietHour is outside 0..23.
	ErrInvalidQuietHour error = serverutil.NewHttpError(http.StatusBadRequest, "Quiet hour must be between 0 and 23.")
	// ErrUpdateTimeZone is returned when timeZone is not a known IANA zone.
	ErrUpdateTimeZone error = serverutil.NewHttpError(http.StatusBadRequest, "Quark couldn't tell what time zone you are in.")
)

// OTAUnitStatus is the systemd state of quark-ota-update.service.
type OTAUnitStatus struct {
	// Loaded is whether the unit exists on this host.
	Loaded bool
	// Active is true while the service is starting or running.
	Active bool
	// ActiveState is systemd's ActiveState (e.g. "inactive", "activating", "failed").
	ActiveState string
	// Result is systemd's Service.Result (e.g. "success", "exit-code", "timeout").
	Result string
}

// OTASystem is everything automatic updates touch on the host, so tests can
// swap it without D-Bus or root.
type OTASystem struct {
	// Unavailable reports why OTA updates cannot be managed here, or ReasonNone.
	Unavailable func(ctx context.Context) Reason
	// UnitStatus reads quark-ota-update.service's state over systemd D-Bus.
	UnitStatus func(ctx context.Context) (OTAUnitStatus, error)
	// StartUpdate starts quark-ota-update.service over systemd D-Bus.
	StartUpdate func(ctx context.Context) error
	// StopUpdate stops quark-ota-update.service over systemd D-Bus when canceled.
	StopUpdate func(ctx context.Context) error
	// RebootDevice reboots the whole device over systemd-logind D-Bus.
	RebootDevice func(ctx context.Context) error
	// BootedToplevel is the store path of the running system, "" when unknown.
	BootedToplevel func() string
	// StateDir holds pending.json, last-good.json, and failed-toplevel.
	StateDir string
}

// DefaultOTASystem is the real NixOS host.
func DefaultOTASystem() OTASystem {
	return OTASystem{
		Unavailable:    otaUnavailableReason,
		UnitStatus:     dbusOTAUnitStatus,
		StartUpdate:    dbusOTAStartUnit,
		StopUpdate:     dbusOTAStopUnit,
		RebootDevice:   dbusRebootDevice,
		BootedToplevel: bootedToplevel,
		StateDir:       DefaultOTAStateDir,
	}
}

// bootedToplevel resolves the running NixOS system, as nix/modules/ota.nix does.
func bootedToplevel() string {
	path, err := filepath.EvalSymlinks("/run/current-system")
	if err != nil {
		return ""
	}
	return path
}

// OTAPendingFile mirrors /var/lib/quark/ota/pending.json written by nix/modules/ota.nix.
type OTAPendingFile struct {
	PreviousToplevel string `json:"previous_toplevel"`
	TargetToplevel   string `json:"target_toplevel"`
	TargetVersion    string `json:"target_version"`
}

// OTALastGoodFile mirrors /var/lib/quark/ota/last-good.json written by nix/modules/ota.nix.
type OTALastGoodFile struct {
	Toplevel   string `json:"toplevel"`
	Version    string `json:"version"`
	VerifiedAt string `json:"verified_at"`
}

// OTAStateFiles is the snapshot of state files under /var/lib/quark/ota.
type OTAStateFiles struct {
	Pending        *OTAPendingFile
	LastGood       *OTALastGoodFile
	FailedToplevel string
	CorruptFiles   []string
}

// AutoUpdateJobParams is the JSON payload stored on an auto-update job.
type AutoUpdateJobParams struct {
	// Trigger is "scheduled" or "manual".
	Trigger string `json:"trigger"`
	// QueuedAt is when a scheduled run was queued. It names the day the run
	// belongs to and bounds how late it may restart the device (#5931).
	QueuedAt time.Time `json:"queuedAt,omitzero"`
}

func (p AutoUpdateJobParams) scheduled() bool { return p.Trigger == "scheduled" }

// AutoUpdateJobDetail is the JSON progress detail saved on an auto-update job.
type AutoUpdateJobDetail struct {
	State   string `json:"state"`
	Message string `json:"message"`
	Version string `json:"version,omitempty"`
}

// TickAction describes what AutoUpdater.Tick decided to do.
type TickAction string

const (
	TickEnqueued                TickAction = "enqueued"
	TickSkippedDisabled         TickAction = "disabled"
	TickSkippedUnavailable      TickAction = "unavailable"
	TickSkippedOutsideQuietHour TickAction = "outside_quiet_hour"
	TickSkippedAlreadyRanToday  TickAction = "already_ran_today"
	TickSkippedVerifying        TickAction = "verifying"
	TickSkippedBackoff          TickAction = "backoff"
	TickSkippedAlreadyRunning   TickAction = "already_running"
)

// TickResult reports what one scheduled Tick did.
type TickResult struct {
	Action TickAction
	JobID  int64
}

// UpdateStatusResponse is returned by GET /api/v1/updates/status and
// PUT /api/v1/updates/settings.
type UpdateStatusResponse struct {
	Available           bool   `json:"available"`
	Reason              string `json:"reason,omitempty"`
	Enabled             bool   `json:"enabled"`
	QuietHour           int    `json:"quietHour"`
	TimeZone            string `json:"timeZone"`
	State               string `json:"state"`
	Message             string `json:"message"`
	InstalledVersion    string `json:"installedVersion"`
	StagedVersion       string `json:"stagedVersion,omitempty"`
	LastGoodVersion     string `json:"lastGoodVersion,omitempty"`
	LastGoodVerifiedAt  string `json:"lastGoodVerifiedAt,omitempty"`
	RolledBack          bool   `json:"rolledBack"`
	LastCheckedAt       string `json:"lastCheckedAt,omitempty"`
	NextRetryAt         string `json:"nextRetryAt,omitempty"`
	ConsecutiveFailures int    `json:"consecutiveFailures"`
	Busy                bool   `json:"busy"`
}

// AutoUpdaterParams configures an AutoUpdater.
type AutoUpdaterParams struct {
	Settings         *settingsutil.Store
	JobQueue         *jobutil.Queue
	EventBus         *eventbus.Bus
	OTASystem        OTASystem
	ActiveUploads    func() int
	HasActiveJobs    func(ctx context.Context) (bool, error)
	Now              func() time.Time
	BusyWaitMax      time.Duration
	BusyPollInterval time.Duration
	UnitWaitMax      time.Duration
	UnitPollInterval time.Duration
}

// AutoUpdater coordinates automatic NixOS OTA updates: reading admin settings,
// waiting for the quiet hour, deferring while uploads or background jobs run,
// restarting the device to finish a scheduled update (#5931), backing off on failures, and exposing plain-language status (#3113).
type AutoUpdater struct {
	settings         *settingsutil.Store
	jobQueue         *jobutil.Queue
	bus              *eventbus.Bus
	ota              OTASystem
	activeUploads    func() int
	hasActiveJobs    func(ctx context.Context) (bool, error)
	now              func() time.Time
	busyWaitMax      time.Duration
	busyPollInterval time.Duration
	unitWaitMax      time.Duration
	unitPollInterval time.Duration

	enqueueMu sync.Mutex
	// rebooting is set, under enqueueMu, once the device accepts a reboot, and
	// stays set until the process goes down with it.
	rebooting bool
}

// NewAutoUpdater builds an AutoUpdater with production defaults for omitted
// timing and clock hooks.
func NewAutoUpdater(params AutoUpdaterParams) *AutoUpdater {
	ota := params.OTASystem
	if ota.StateDir == "" {
		ota.StateDir = DefaultOTAStateDir
	}
	if ota.Unavailable == nil {
		ota.Unavailable = DefaultOTASystem().Unavailable
	}
	if ota.UnitStatus == nil {
		ota.UnitStatus = DefaultOTASystem().UnitStatus
	}
	if ota.StartUpdate == nil {
		ota.StartUpdate = DefaultOTASystem().StartUpdate
	}
	if ota.StopUpdate == nil {
		ota.StopUpdate = DefaultOTASystem().StopUpdate
	}
	if ota.RebootDevice == nil {
		ota.RebootDevice = DefaultOTASystem().RebootDevice
	}
	if ota.BootedToplevel == nil {
		ota.BootedToplevel = DefaultOTASystem().BootedToplevel
	}
	now := params.Now
	if now == nil {
		now = time.Now
	}
	busyWaitMax := params.BusyWaitMax
	if busyWaitMax <= 0 {
		busyWaitMax = DefaultAutoUpdateBusyWaitMax
	}
	busyPoll := params.BusyPollInterval
	if busyPoll <= 0 {
		busyPoll = DefaultAutoUpdateBusyPollInterval
	}
	unitWaitMax := params.UnitWaitMax
	if unitWaitMax <= 0 {
		unitWaitMax = DefaultAutoUpdateUnitWaitMax
	}
	unitPoll := params.UnitPollInterval
	if unitPoll <= 0 {
		unitPoll = DefaultAutoUpdateUnitPollInterval
	}
	hasActiveJobs := params.HasActiveJobs
	if hasActiveJobs == nil && params.JobQueue != nil {
		q := params.JobQueue
		hasActiveJobs = func(ctx context.Context) (bool, error) {
			return q.HasActiveOtherJobs(ctx, AutoUpdateKind)
		}
	}
	return &AutoUpdater{
		settings:         params.Settings,
		jobQueue:         params.JobQueue,
		bus:              params.EventBus,
		ota:              ota,
		activeUploads:    params.ActiveUploads,
		hasActiveJobs:    hasActiveJobs,
		now:              now,
		busyWaitMax:      busyWaitMax,
		busyPollInterval: busyPoll,
		unitWaitMax:      unitWaitMax,
		unitPollInterval: unitPoll,
	}
}

// BackoffDuration returns the bounded exponential backoff after n consecutive
// failed update runs: 24h, 48h, 96h, capped at 7 days.
func BackoffDuration(consecutiveFailures int) time.Duration {
	switch {
	case consecutiveFailures <= 0:
		return 0
	case consecutiveFailures == 1:
		return 24 * time.Hour
	case consecutiveFailures == 2:
		return 48 * time.Hour
	case consecutiveFailures == 3:
		return 96 * time.Hour
	default:
		return 7 * 24 * time.Hour
	}
}

// Status reports automatic update availability, settings, OTA files, backoff,
// and plain-language status for the admin UI.
func (u *AutoUpdater) Status(ctx context.Context) UpdateStatusResponse {
	cfg := u.readSettings()
	state := u.readState()
	busyKind, busy := u.busyState(ctx)

	resp := UpdateStatusResponse{
		Enabled:             cfg.Enabled,
		QuietHour:           cfg.QuietHour,
		TimeZone:            cfg.TimeZone,
		InstalledVersion:    installedVersionLabel(),
		ConsecutiveFailures: state.ConsecutiveFailures,
		Busy:                busy,
	}
	if state.LastCheckedAt != nil {
		resp.LastCheckedAt = state.LastCheckedAt.UTC().Format(time.RFC3339)
	}
	if state.NextRetryAt != nil {
		resp.NextRetryAt = state.NextRetryAt.UTC().Format(time.RFC3339)
	}

	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		resp.Reason = string(reason)
		resp.State = "unavailable"
		resp.Message = msgUpdatesUnavailable
		return resp
	}

	resp.Available = true
	otaFiles := readOTAStateFiles(u.ota.StateDir)
	if otaFiles.Pending != nil {
		resp.StagedVersion = otaFiles.Pending.TargetVersion
	}
	if otaFiles.LastGood != nil {
		resp.LastGoodVersion = otaFiles.LastGood.Version
		resp.LastGoodVerifiedAt = otaFiles.LastGood.VerifiedAt
	}
	resp.RolledBack = otaFiles.FailedToplevel != ""

	unitStatus, _ := u.ota.UnitStatus(ctx)
	jobActive, _ := u.hasActiveUpdateJob(ctx)

	switch {
	case unitStatus.Active || jobActive:
		if state.LastOutcome == "deferred" && busy {
			resp.State = "deferred"
			resp.Message = waitingBusyMessage(busyKind)
		} else {
			resp.State = "checking"
			resp.Message = msgCheckingUpdates
		}
	case otaFiles.Pending != nil:
		resp.State = "staged"
		resp.Message = stagedUpdateMessage(otaFiles.Pending.TargetVersion)
		if cfg.Enabled {
			resp.Message = scheduledStagedMessage(otaFiles.Pending.TargetVersion, nextRunLabel(cfg, state, u.now()))
		}
	case state.LastOutcome == "failed" && state.ConsecutiveFailures > 0:
		resp.State = "failed"
		resp.Message = nonEmpty(state.LastError, msgUpdateFailed)
	case otaFiles.FailedToplevel != "":
		resp.State = "rolled_back"
		resp.Message = msgRolledBack
	case state.LastOutcome == "deferred":
		resp.State = "deferred"
		resp.Message = nonEmpty(state.LastError, msgDeferredNextWindow)
	case state.LastOutcome == "up_to_date" || otaFiles.LastGood != nil:
		resp.State = "up_to_date"
		resp.Message = msgUpToDate
	default:
		resp.State = "idle"
		resp.Message = idleMessage(cfg)
	}
	return resp
}

// UpdateSettings validates and persists the admin's automatic update choice,
// publishes auto_update_settings_changed, and returns the updated status.
func (u *AutoUpdater) UpdateSettings(ctx context.Context, enabled bool, quietHour *int, timeZone *string) (UpdateStatusResponse, error) {
	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		return UpdateStatusResponse{}, ErrUpdatesUnavailable
	}
	if u.settings == nil {
		return UpdateStatusResponse{}, settingsutil.ErrNotBound
	}
	cfg := u.readSettings()
	cfg.Enabled = enabled
	if quietHour != nil {
		if err := settingsutil.ValidateQuietHour(*quietHour); err != nil {
			return UpdateStatusResponse{}, ErrInvalidQuietHour
		}
		cfg.QuietHour = *quietHour
	}
	if timeZone != nil {
		if _, err := settingsutil.LoadTimeZone(*timeZone); err != nil {
			return UpdateStatusResponse{}, ErrUpdateTimeZone
		}
		cfg.TimeZone = *timeZone
	}
	if err := u.settings.SetAutoUpdate(cfg); err != nil {
		return UpdateStatusResponse{}, err
	}
	if u.bus != nil {
		u.bus.Publish(eventbus.Event{
			Kind: eventbus.EventAutoUpdateSettingsChanged,
			Data: eventbus.AutoUpdateSettingsChanged{
				Enabled:   cfg.Enabled,
				QuietHour: cfg.QuietHour,
			},
		})
	}
	return u.Status(ctx), nil
}

// TriggerCheck enqueues a manual update check through the same job path used
// by scheduled automatic updates.
func (u *AutoUpdater) TriggerCheck(ctx context.Context) (int64, error) {
	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		return 0, ErrUpdatesUnavailable
	}
	if u.jobQueue == nil {
		return 0, errors.New("job queue is not available")
	}
	u.enqueueMu.Lock()
	defer u.enqueueMu.Unlock()

	if busy, err := u.isUpdateInFlight(ctx); err != nil {
		return 0, err
	} else if busy {
		return 0, ErrUpdateAlreadyRunning
	}

	res, err := u.jobQueue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   AutoUpdateKind,
		Name:   "Check for Quark updates",
		Params: AutoUpdateJobParams{Trigger: "manual"},
		UserID: 0,
	})
	if err != nil {
		return 0, err
	}
	return res.Job.ID, nil
}

// CanRebootDevice reports whether Quark may reboot this device: only on an
// appliance whose updates it manages, never in a container or beside other
// software on a shared host (#5930).
func (u *AutoUpdater) CanRebootDevice(ctx context.Context) bool {
	return u.ota.Unavailable(ctx) == ReasonNone
}

// RebootDevice reboots the device, which also finishes a staged update. An
// update is staged as the next boot entry, so restarting Quark alone leaves the
// old version running (#5276). It refuses while an update check runs, since
// that may be rewriting the boot entry. It returns once the device has accepted
// or refused the reboot; the caller can still answer its request then, because
// shutting down lets Quark finish the requests it is serving.
func (u *AutoUpdater) RebootDevice(ctx context.Context) error {
	return u.reboot(ctx, false)
}

// RestartDevice is RebootDevice for the older endpoint that only finishes
// updates: it also refuses when no update is staged.
func (u *AutoUpdater) RestartDevice(ctx context.Context) error {
	return u.reboot(ctx, true)
}

func (u *AutoUpdater) reboot(ctx context.Context, onlyWhenStaged bool) error {
	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		return ErrUpdatesUnavailable
	}
	u.enqueueMu.Lock()
	defer u.enqueueMu.Unlock()

	if inFlight, err := u.isUpdateInFlight(ctx); err != nil {
		return err
	} else if inFlight {
		return ErrUpdateAlreadyRunning
	}
	if onlyWhenStaged && readOTAStateFiles(u.ota.StateDir).Pending == nil {
		return ErrNoUpdateToFinish
	}
	return u.rebootLocked(ctx)
}

// rebootLocked reboots the device once. The caller holds enqueueMu.
func (u *AutoUpdater) rebootLocked(ctx context.Context) error {
	if u.rebooting {
		return ErrDeviceRestarting
	}
	log.Println("[updates] restarting the device")
	if err := u.ota.RebootDevice(ctx); err != nil {
		return err
	}
	u.rebooting = true
	return nil
}

// Tick evaluates whether a scheduled automatic update should start right now,
// based on the stored admin setting and its time zone, the daily run guard, and
// failure backoff. An update that is already waiting only needs a restart, so
// failed downloads do not hold it back.
func (u *AutoUpdater) Tick(ctx context.Context) (TickResult, error) {
	cfg := u.readSettings()
	if !cfg.Enabled {
		return TickResult{Action: TickSkippedDisabled}, nil
	}
	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		return TickResult{Action: TickSkippedUnavailable}, nil
	}
	now := u.now().In(cfg.Location())
	if !scheduledRunDue(now, cfg.QuietHour) {
		return TickResult{Action: TickSkippedOutsideQuietHour}, nil
	}
	state := u.readState()
	if state.LastScheduledDay == now.Format(dayFormat) {
		return TickResult{Action: TickSkippedAlreadyRanToday}, nil
	}
	pending := readOTAStateFiles(u.ota.StateDir).Pending
	if u.isBooted(pending) {
		return TickResult{Action: TickSkippedVerifying}, nil
	}
	if pending == nil && state.NextRetryAt != nil && now.Before(*state.NextRetryAt) {
		return TickResult{Action: TickSkippedBackoff}, nil
	}
	if u.jobQueue == nil {
		return TickResult{}, errors.New("job queue is not available")
	}

	u.enqueueMu.Lock()
	defer u.enqueueMu.Unlock()

	if inFlight, err := u.isUpdateInFlight(ctx); err != nil {
		return TickResult{}, err
	} else if inFlight {
		return TickResult{Action: TickSkippedAlreadyRunning}, nil
	}

	res, err := u.jobQueue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   AutoUpdateKind,
		Name:   "Automatic Quark update",
		Params: AutoUpdateJobParams{Trigger: "scheduled", QueuedAt: now},
		UserID: 0,
	})
	if err != nil {
		return TickResult{}, err
	}
	return TickResult{Action: TickEnqueued, JobID: res.Job.ID}, nil
}

// isBooted reports whether the device already runs pending and the health check
// has yet to confirm it, so there is nothing to restart for.
func (u *AutoUpdater) isBooted(pending *OTAPendingFile) bool {
	return pending != nil && pending.TargetToplevel != "" && pending.TargetToplevel == u.ota.BootedToplevel()
}

// JobHandler returns the jobutil.Handler that runs automatic and manual update
// checks with busy-work deferral, D-Bus triggering, backoff, and SSE events.
func (u *AutoUpdater) JobHandler() jobutil.Handler {
	return jobutil.Handler{
		Run:      u.runJob,
		OnCancel: u.cancelScheduledRun,
	}
}

func (u *AutoUpdater) runJob(ctx context.Context, rawParams json.RawMessage, report func(float64)) error {
	var params AutoUpdateJobParams
	_ = json.Unmarshal(rawParams, &params)
	jobID := jobutil.JobID(ctx)

	if reason := u.ota.Unavailable(ctx); reason != ReasonNone {
		return ErrUpdatesUnavailable
	}
	if !params.scheduled() {
		return u.downloadUpdate(ctx, jobID, "", report)
	}

	queuedAt := params.QueuedAt
	if queuedAt.IsZero() {
		queuedAt = u.now()
	}
	cfg := u.readSettings()
	if !cfg.Enabled {
		return nil
	}
	day := queuedAt.In(cfg.Location()).Format(dayFormat)
	pending := readOTAStateFiles(u.ota.StateDir).Pending
	// A restart puts the interrupted job back in the queue, so a run that
	// already restarted the device can start again after it.
	if u.readState().LastScheduledDay == day || u.isBooted(pending) {
		return nil
	}
	if pending == nil {
		if err := u.downloadUpdate(ctx, jobID, day, report); err != nil {
			return err
		}
		if readOTAStateFiles(u.ota.StateDir).Pending == nil {
			return nil
		}
	}
	return u.finishScheduledUpdate(ctx, jobID, cfg, queuedAt)
}

// downloadUpdate runs quark-ota-update.service, which downloads and stages a
// newer version, and records how it went. scheduledDay is the day a scheduled
// run belongs to, "" for a check an admin started.
func (u *AutoUpdater) downloadUpdate(ctx context.Context, jobID int64, scheduledDay string, report func(float64)) error {
	// Never start an update while uploads, backups, conversions, or other jobs
	// are running: wait up to busyWaitMax, then defer cleanly without counting
	// as a failure.
	deferred, err := u.waitUntilIdle(ctx, jobID, scheduledDay)
	if err != nil {
		return err
	}
	if deferred {
		report(1)
		return nil
	}

	report(0.2)
	u.recordDetailAndPublish(ctx, jobID, "checking", msgCheckingUpdates, "")

	if err := u.ota.StartUpdate(ctx); err != nil {
		u.recordFailure(ctx, jobID, msgUpdateFailed, fmt.Errorf("start %s: %w", OTAUnitName, err))
		return fmt.Errorf("start %s: %w", OTAUnitName, err)
	}

	report(0.4)
	unitStatus, err := u.waitForUnit(ctx)
	if err != nil {
		if ctx.Err() != nil {
			u.stopUnitBestEffort()
			return ctx.Err()
		}
		if errors.Is(err, errOTAUnitTimeout) {
			u.stopUnitBestEffort()
			u.recordFailure(ctx, jobID, msgUpdateTimedOut, err)
			return err
		}
		u.recordFailure(ctx, jobID, msgUpdateFailed, err)
		return err
	}

	if unitStatus.ActiveState == "failed" || (unitStatus.Result != "" && unitStatus.Result != "success") {
		diag := fmt.Errorf("%s failed (activeState=%s result=%s)", OTAUnitName, unitStatus.ActiveState, unitStatus.Result)
		u.recordFailure(ctx, jobID, msgUpdateFailed, diag)
		return diag
	}

	now := u.now()
	otaFiles := readOTAStateFiles(u.ota.StateDir)
	state := u.readState()
	state.LastCheckedAt = &now
	state.LastAttemptAt = &now
	state.ConsecutiveFailures = 0
	state.NextRetryAt = nil
	// A scheduled run that staged an update is not over until it has restarted
	// the device.
	if scheduledDay != "" && otaFiles.Pending == nil {
		state.LastScheduledDay = scheduledDay
	}

	var eventState, msg, version string
	switch {
	case otaFiles.Pending != nil:
		state.LastOutcome = "staged"
		state.LastError = ""
		eventState = "staged"
		version = otaFiles.Pending.TargetVersion
		msg = stagedUpdateMessage(version)
	case otaFiles.FailedToplevel != "":
		state.LastOutcome = "skipped_failed_release"
		state.LastError = msgRolledBack
		eventState = "rolled_back"
		msg = msgRolledBack
	default:
		state.LastOutcome = "up_to_date"
		state.LastError = ""
		eventState = "up_to_date"
		msg = msgUpToDate
	}
	u.saveState(state)
	u.recordDetailAndPublish(ctx, jobID, eventState, msg, version)
	report(1)
	return nil
}

var errOTAUnitTimeout = errors.New("timed out waiting for quark-ota-update.service")

// waitUntilIdle waits up to busyWaitMax while uploads or other background jobs
// are active. It returns deferred=true if work was still active when the wait
// expired, which also ends the run of scheduledDay, if any.
func (u *AutoUpdater) waitUntilIdle(ctx context.Context, jobID int64, scheduledDay string) (bool, error) {
	busyKind, busy := u.busyState(ctx)
	if !busy {
		return false, nil
	}

	now := u.now()
	deadline := now.Add(u.busyWaitMax)
	waitMsg := waitingBusyMessage(busyKind)
	state := u.readState()
	state.LastCheckedAt = &now
	state.LastOutcome = "deferred"
	state.LastError = waitMsg
	u.saveState(state)
	u.recordDetailAndPublish(ctx, jobID, "deferred", waitMsg, "")

	ticker := time.NewTicker(u.busyPollInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return false, ctx.Err()
		case <-ticker.C:
			busyKind, busy = u.busyState(ctx)
			if !busy {
				return false, nil
			}
			now = u.now()
			if !now.Before(deadline) {
				state = u.readState()
				state.LastCheckedAt = &now
				state.LastAttemptAt = &now
				state.LastOutcome = "deferred"
				state.LastError = msgDeferredNextWindow
				if scheduledDay != "" {
					state.LastScheduledDay = scheduledDay
				}
				u.saveState(state)
				u.recordDetailAndPublish(ctx, jobID, "deferred", msgDeferredNextWindow, "")
				return true, nil
			}
			waitMsg = waitingBusyMessage(busyKind)
			u.recordDetail(ctx, jobID, "deferred", waitMsg, "")
		}
	}
}

func (u *AutoUpdater) waitForUnit(ctx context.Context) (OTAUnitStatus, error) {
	deadline := u.now().Add(u.unitWaitMax)
	ticker := time.NewTicker(u.unitPollInterval)
	defer ticker.Stop()

	for {
		st, err := u.ota.UnitStatus(ctx)
		if err != nil {
			return OTAUnitStatus{}, fmt.Errorf("read %s status: %w", OTAUnitName, err)
		}
		if !st.Active {
			return st, nil
		}
		if !u.now().Before(deadline) {
			return st, errOTAUnitTimeout
		}
		select {
		case <-ctx.Done():
			return OTAUnitStatus{}, ctx.Err()
		case <-ticker.C:
		}
	}
}

func (u *AutoUpdater) stopUnitBestEffort() {
	stopCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := u.ota.StopUpdate(stopCtx); err != nil {
		log.Printf("[updates] stop %s after cancel/timeout: %v", OTAUnitName, err)
	}
}

func (u *AutoUpdater) recordFailure(ctx context.Context, jobID int64, plainMsg string, diag error) {
	log.Printf("[updates] automatic update failed: %v", diag)
	now := u.now()
	state := u.readState()
	state.LastCheckedAt = &now
	state.LastAttemptAt = &now
	state.LastOutcome = "failed"
	state.LastError = plainMsg
	state.ConsecutiveFailures++
	retryAt := now.Add(BackoffDuration(state.ConsecutiveFailures))
	state.NextRetryAt = &retryAt
	u.saveState(state)
	u.recordDetailAndPublish(ctx, jobID, "failed", plainMsg, "")
}

func (u *AutoUpdater) recordDetail(ctx context.Context, jobID int64, state, msg, version string) {
	if u.jobQueue == nil || jobID == 0 {
		return
	}
	if err := u.jobQueue.UpdateDetail(context.WithoutCancel(ctx), jobID, AutoUpdateJobDetail{
		State:   state,
		Message: msg,
		Version: version,
	}); err != nil {
		log.Printf("[updates] update job %d detail: %v", jobID, err)
	}
}

func (u *AutoUpdater) recordDetailAndPublish(ctx context.Context, jobID int64, state, msg, version string) {
	u.recordDetail(ctx, jobID, state, msg, version)
	if u.bus != nil {
		u.bus.Publish(eventbus.Event{
			Kind: eventbus.EventAutoUpdateStatusChanged,
			Data: eventbus.AutoUpdateStatusChanged{
				State:   state,
				Message: msg,
				Version: version,
				JobID:   jobID,
			},
		})
	}
}

func (u *AutoUpdater) readSettings() settingsutil.AutoUpdateSettings {
	if u.settings == nil {
		return settingsutil.AutoUpdateSettings{Enabled: false, QuietHour: settingsutil.DefaultAutoUpdateQuietHour}
	}
	return u.settings.GetAutoUpdate()
}

func (u *AutoUpdater) readState() settingsutil.AutoUpdateState {
	if u.settings == nil {
		return settingsutil.AutoUpdateState{}
	}
	return u.settings.GetAutoUpdateState()
}

func (u *AutoUpdater) saveState(state settingsutil.AutoUpdateState) {
	if u.settings == nil {
		return
	}
	if err := u.settings.SetAutoUpdateState(state); err != nil {
		log.Printf("[updates] save auto-update state: %v", err)
	}
}

func (u *AutoUpdater) isUpdateInFlight(ctx context.Context) (bool, error) {
	if active, err := u.hasActiveUpdateJob(ctx); err != nil {
		return false, err
	} else if active {
		return true, nil
	}
	st, err := u.ota.UnitStatus(ctx)
	if err != nil {
		return false, err
	}
	return st.Active, nil
}

func (u *AutoUpdater) hasActiveUpdateJob(ctx context.Context) (bool, error) {
	if u.jobQueue == nil {
		return false, nil
	}
	return u.jobQueue.HasActiveKind(ctx, AutoUpdateKind)
}

type busyKind string

const (
	busyNone          busyKind = ""
	busyUploads       busyKind = "uploads"
	busyJobs          busyKind = "jobs"
	busyUploadsAndJob busyKind = "uploads_and_jobs"
)

func (u *AutoUpdater) busyState(ctx context.Context) (busyKind, bool) {
	uploadsBusy := u.activeUploads != nil && u.activeUploads() > 0
	jobsBusy := false
	if u.hasActiveJobs != nil {
		active, err := u.hasActiveJobs(ctx)
		if err != nil {
			// Fail safe: if we cannot check active jobs, assume busy so we
			// never interrupt an in-flight backup or conversion.
			log.Printf("[updates] check active jobs: %v", err)
			jobsBusy = true
		} else {
			jobsBusy = active
		}
	}
	switch {
	case uploadsBusy && jobsBusy:
		return busyUploadsAndJob, true
	case uploadsBusy:
		return busyUploads, true
	case jobsBusy:
		return busyJobs, true
	default:
		return busyNone, false
	}
}

func waitingBusyMessage(kind busyKind) string {
	switch kind {
	case busyUploads:
		return "Waiting for uploads to finish before updating."
	case busyJobs:
		return "Waiting for backups and other tasks to finish before updating."
	default:
		return "Waiting for uploads, backups, and other tasks to finish before updating."
	}
}

func stagedUpdateMessage(version string) string {
	version = strings.TrimSpace(version)
	if version == "" {
		return msgUpdateReadyGeneric
	}
	return fmt.Sprintf("Version %s is ready and will finish installing when the device restarts.", version)
}

func idleMessage(cfg settingsutil.AutoUpdateSettings) string {
	if !cfg.Enabled {
		return msgUpdatesOff
	}
	return fmt.Sprintf("Automatic updates are on and will check around %s.", quietHourLabel(cfg))
}

func formatQuietHour(hour int) string {
	switch {
	case hour == 0:
		return "12:00 AM"
	case hour < 12:
		return fmt.Sprintf("%d:00 AM", hour)
	case hour == 12:
		return "12:00 PM"
	default:
		return fmt.Sprintf("%d:00 PM", hour-12)
	}
}

func installedVersionLabel() string {
	v := versionutil.GetVersion()
	return v.Semver
}

func nonEmpty(s, fallback string) string {
	if strings.TrimSpace(s) != "" {
		return s
	}
	return fallback
}

// readOTAStateFiles reads the small host-owned state files written by
// nix/modules/ota.nix under stateDir. Missing files are normal; corrupt files
// are logged and recorded without failing status reads. A pending update recorded
// as failed is not waiting for anything, so it is left out.
func readOTAStateFiles(stateDir string) OTAStateFiles {
	var out OTAStateFiles
	if stateDir == "" {
		return out
	}

	if data, ok, err := readBoundedFile(filepath.Join(stateDir, "pending.json"), maxOTAStateFileBytes); err != nil {
		log.Printf("[updates] read pending.json: %v", err)
		out.CorruptFiles = append(out.CorruptFiles, "pending.json")
	} else if ok {
		var pending OTAPendingFile
		if err := json.Unmarshal(data, &pending); err != nil {
			log.Printf("[updates] parse pending.json: %v", err)
			out.CorruptFiles = append(out.CorruptFiles, "pending.json")
		} else {
			out.Pending = &pending
		}
	}

	if data, ok, err := readBoundedFile(filepath.Join(stateDir, "last-good.json"), maxOTAStateFileBytes); err != nil {
		log.Printf("[updates] read last-good.json: %v", err)
		out.CorruptFiles = append(out.CorruptFiles, "last-good.json")
	} else if ok {
		var lastGood OTALastGoodFile
		if err := json.Unmarshal(data, &lastGood); err != nil {
			log.Printf("[updates] parse last-good.json: %v", err)
			out.CorruptFiles = append(out.CorruptFiles, "last-good.json")
		} else {
			out.LastGood = &lastGood
		}
	}

	if data, ok, err := readBoundedFile(filepath.Join(stateDir, "failed-toplevel"), maxOTAStateFileBytes); err != nil {
		log.Printf("[updates] read failed-toplevel: %v", err)
		out.CorruptFiles = append(out.CorruptFiles, "failed-toplevel")
	} else if ok {
		out.FailedToplevel = strings.TrimSpace(string(data))
	}
	if out.Pending != nil && out.FailedToplevel != "" && out.Pending.TargetToplevel == out.FailedToplevel {
		out.Pending = nil
	}

	return out
}

func readBoundedFile(path string, maxBytes int64) ([]byte, bool, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	defer func() { _ = f.Close() }()

	data, err := io.ReadAll(io.LimitReader(f, maxBytes+1))
	if err != nil {
		return nil, false, err
	}
	if int64(len(data)) > maxBytes {
		return nil, false, fmt.Errorf("file %s exceeds %d bytes", path, maxBytes)
	}
	return data, true, nil
}

// UpdatesDeps holds the dependencies required by the admin updates router.
type UpdatesDeps struct {
	Updater *AutoUpdater
}

// NewUpdatesRouter returns the admin-only routes for automatic Quark updates (#3113).
// Mount it behind middleware.RequireAdmin.
func NewUpdatesRouter(deps UpdatesDeps) serverutil.Router {
	return &updatesRouter{deps: deps}
}

type updatesRouter struct {
	deps UpdatesDeps
}

type updateSettingsBody struct {
	Enabled   *bool   `json:"enabled" binding:"required"`
	QuietHour *int    `json:"quietHour,omitempty"`
	TimeZone  *string `json:"timeZone,omitempty"`
}

type checkUpdateResponse struct {
	JobID int64 `json:"jobId"`
}

var updatesRouteOps = map[string]serverutil.OperationSpec{
	"GET /updates/status": {
		Summary:     "Get automatic update status",
		Description: "Reports whether automatic updates are available on this Quark, the saved on/off, quiet-hour and time zone settings, any staged or rolled-back release, failure backoff timing, and a plain-language status message, which says when the device will restart by itself while an update waits. timeZone is empty when none is stored, and quietHour is then in UTC. Admin-only.",
		Tags:        []string{"updates"},
		Response:    UpdateStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /updates/settings": {
		Summary:         "Update automatic update settings",
		Description:     "Turns automatic Quark updates on or off and optionally sets the quiet hour (0-23) and timeZone, the IANA zone that hour is in. While they are on, the device checks once a day at that hour and restarts by itself to finish an update, once uploads, backups and other jobs are done. An omitted field keeps its saved value. Publishes auto_update_settings_changed. Admin-only.",
		Tags:            []string{"updates"},
		Request:         updateSettingsBody{},
		RequestRequired: true,
		RequestDesc:     "Automatic update settings",
		Response:        UpdateStatusResponse{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"POST /updates/check": {
		Summary:        "Check for updates now",
		Description:    "Queues an update check job through the same busy-aware, signed NixOS OTA update path used by scheduled automatic updates. Defers while uploads, backups, or other background jobs are running. Admin-only.",
		Tags:           []string{"updates"},
		ResponseStatus: http.StatusAccepted,
		Response:       checkUpdateResponse{},
		Errors:         []int{401, 403, 409, 500},
	},
	"POST /updates/restart-device": {
		Summary:        "Restart the device to finish an update",
		Description:    "Reboots the whole device through systemd-logind so a staged update finishes installing. Everything on the device stops, and it is unreachable for a few minutes. Afterwards GET /updates/status no longer reports staged: it reports up_to_date, or rolled_back when the new version did not start properly. Answers 409 when automatic updates are unavailable, no update is staged, an update check is running, or a restart is already in progress. Kept for installed apps; POST /admin/restart also restarts the device when no update is staged. Admin-only.",
		Tags:           []string{"updates"},
		ResponseStatus: http.StatusAccepted,
		Errors:         []int{401, 403, 409, 500},
	},
}

func (r *updatesRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/updates/status", r.getStatus),
		serverutil.ApiRoute(http.MethodPut, "/updates/settings", r.updateSettings),
		serverutil.ApiRoute(http.MethodPost, "/updates/check", r.checkNow),
		serverutil.ApiRoute(http.MethodPost, "/updates/restart-device", r.restartDevice),
	}, updatesRouteOps)
}

func (r *updatesRouter) getStatus(c *gin.Context) *serverutil.Response {
	if r.deps.Updater == nil {
		return serverutil.InternalServerError(errors.New("automatic updater is not configured"))
	}
	return serverutil.Ok().WithData(r.deps.Updater.Status(c.Request.Context()))
}

func (r *updatesRouter) updateSettings(c *gin.Context) *serverutil.Response {
	if r.deps.Updater == nil {
		return serverutil.InternalServerError(errors.New("automatic updater is not configured"))
	}
	var req updateSettingsBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	status, err := r.deps.Updater.UpdateSettings(c.Request.Context(), *req.Enabled, req.QuietHour, req.TimeZone)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(status)
}

func (r *updatesRouter) checkNow(c *gin.Context) *serverutil.Response {
	if r.deps.Updater == nil {
		return serverutil.InternalServerError(errors.New("automatic updater is not configured"))
	}
	jobID, err := r.deps.Updater.TriggerCheck(c.Request.Context())
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(checkUpdateResponse{JobID: jobID})
}

func (r *updatesRouter) restartDevice(c *gin.Context) *serverutil.Response {
	if r.deps.Updater == nil {
		return serverutil.InternalServerError(errors.New("automatic updater is not configured"))
	}
	if err := r.deps.Updater.RestartDevice(c.Request.Context()); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted()
}

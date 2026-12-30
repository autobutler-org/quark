package system

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"time"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// maxScheduledRestartDelay is how long after a scheduled run was queued it may
// still restart the device. It covers the waits a run makes on its own. A run
// that a power cut or a full queue held up for longer leaves its update for the
// next chosen hour, rather than restarting in the middle of the day (#5931).
const maxScheduledRestartDelay = 2 * time.Hour

// dayFormat is how the date of a scheduled run is stored.
const dayFormat = "2006-01-02"

// scheduledRunDue reports whether now, in the setting's zone, is in the hour
// the scheduled run belongs to: hour itself, or the hour after it on a day when
// the clocks go forward over it.
func scheduledRunDue(now time.Time, hour int) bool {
	if now.Hour() == hour {
		return true
	}
	hourAgo := now.Add(-time.Hour).Hour()
	skipped := (hourAgo + 1) % 24
	return skipped == hour && now.Hour() == (hourAgo+2)%24
}

// nextRunLabel says when the next scheduled run is, such as "tomorrow around
// 3:00 AM". An hour with no stored zone is named as UTC.
func nextRunLabel(cfg settingsutil.AutoUpdateSettings, state settingsutil.AutoUpdateState, now time.Time) string {
	now = now.In(cfg.Location())
	day := "today"
	passed := now.Hour() > cfg.QuietHour && !scheduledRunDue(now, cfg.QuietHour)
	if passed || state.LastScheduledDay == now.Format(dayFormat) {
		day = "tomorrow"
	}
	return day + " around " + quietHourLabel(cfg)
}

func quietHourLabel(cfg settingsutil.AutoUpdateSettings) string {
	label := formatQuietHour(cfg.QuietHour)
	if cfg.TimeZone == "" {
		label += " UTC"
	}
	return label
}

// finishScheduledUpdate restarts the device into the update that is waiting,
// once nothing else is running. It leaves the update waiting for the next
// chosen hour when Quark stays busy, and restarts nothing when the admin turned
// automatic updates off or changed the schedule since the run began with cfg.
func (u *AutoUpdater) finishScheduledUpdate(ctx context.Context, jobID int64, cfg settingsutil.AutoUpdateSettings, queuedAt time.Time) error {
	day := queuedAt.In(cfg.Location()).Format(dayFormat)
	deferred, err := u.waitUntilIdle(ctx, jobID, day)
	if err != nil {
		return err
	}

	state := u.readState()
	state.LastOutcome = "staged"
	state.LastError = ""
	pending := readOTAStateFiles(u.ota.StateDir).Pending
	if deferred || pending == nil {
		u.saveState(state)
		return nil
	}
	if u.readSettings() != cfg {
		u.saveState(state)
		u.recordDetailAndPublish(ctx, jobID, "staged", stagedUpdateMessage(pending.TargetVersion), pending.TargetVersion)
		return nil
	}
	// Saved before the restart, so the run is over whatever the restart
	// interrupts, and the device comes back without restarting again.
	state.LastScheduledDay = day
	u.saveState(state)
	if u.now().Sub(queuedAt) > maxScheduledRestartDelay {
		u.recordDetailAndPublish(ctx, jobID, "staged", stagedUpdateMessage(pending.TargetVersion), pending.TargetVersion)
		return nil
	}

	u.recordDetailAndPublish(ctx, jobID, "staged", restartingMessage(pending.TargetVersion), pending.TargetVersion)
	if err := u.rebootForSchedule(ctx); err != nil {
		u.recordDetailAndPublish(ctx, jobID, "failed", msgRestartFailed, pending.TargetVersion)
		return fmt.Errorf("restart the device to finish an update: %w", err)
	}
	return nil
}

// rebootForSchedule reboots the device from inside the scheduled run, whose own
// job keeps any other update check from starting.
func (u *AutoUpdater) rebootForSchedule(ctx context.Context) error {
	u.enqueueMu.Lock()
	defer u.enqueueMu.Unlock()

	if unit, err := u.ota.UnitStatus(ctx); err != nil {
		return err
	} else if unit.Active {
		return ErrUpdateAlreadyRunning
	}
	return u.rebootLocked(ctx)
}

// cancelScheduledRun ends today's scheduled run when an admin postpones it, so
// the next Tick in the same hour does not start it, and restart the device,
// again.
func (u *AutoUpdater) cancelScheduledRun(_ context.Context, jobID int64, rawParams json.RawMessage) {
	var params AutoUpdateJobParams
	if err := json.Unmarshal(rawParams, &params); err != nil {
		log.Printf("[updates] read canceled job %d: %v", jobID, err)
		return
	}
	if !params.scheduled() || params.QueuedAt.IsZero() {
		return
	}
	state := u.readState()
	state.LastScheduledDay = params.QueuedAt.In(u.readSettings().Location()).Format(dayFormat)
	u.saveState(state)
}

func restartingMessage(version string) string {
	if version == "" {
		return "Restarting the device to finish installing an update."
	}
	return fmt.Sprintf("Restarting the device to finish installing version %s.", version)
}

// scheduledStagedMessage says when the device will restart by itself into the
// update that is waiting.
func scheduledStagedMessage(version, when string) string {
	name := "A new update"
	if version != "" {
		name = "Version " + version
	}
	return fmt.Sprintf("%s is ready. The device will restart by itself %s to finish installing it, and will be away for a few minutes.", name, when)
}

package backup

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"maps"
	"slices"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// checkKeyPrefix, followed by a backup drive's serial, is the settings row
// holding the drive's last scheduled check as a JSON [Check] (#4447). A drive
// with no row, or one nobody can read, has never been checked.
const checkKeyPrefix = "backupCheck:"

// CheckEvery is how long a check stays fresh: an attached backup drive is
// checked again once its last check is this old, even with no new backup.
const CheckEvery = 7 * 24 * time.Hour

// Check is the last scheduled check of one backup drive's newest run.
type Check struct {
	// CheckedAt is when the check finished.
	CheckedAt time.Time `json:"checkedAt"`
	// Run is the run that was checked.
	Run string `json:"run"`
	// Passed is false when restic found anything wrong.
	Passed bool `json:"passed"`
}

// Passed reports whether a check found nothing wrong.
func (r *VerifyResult) Passed() bool {
	return len(r.Missing) == 0 && len(r.Corrupted) == 0 && len(r.Errors) == 0
}

// ReadCheck reads a backup drive's last check. A drive never checked returns
// the zero Check.
func ReadCheck(ctx context.Context, queries db.Querier, serial string) (Check, error) {
	value, err := queries.GetSetting(ctx, checkKeyPrefix+serial)
	if errors.Is(err, sql.ErrNoRows) {
		return Check{}, nil
	}
	if err != nil {
		return Check{}, fmt.Errorf("read the last check of drive %q: %w", serial, err)
	}
	var check Check
	if err := json.Unmarshal([]byte(value), &check); err != nil {
		return Check{}, nil
	}
	return check, nil
}

// FailedChecks lists the backup drives whose last check failed, by serial.
// A drive that is away keeps its last result.
func FailedChecks(ctx context.Context, queries db.Querier) (map[string]Check, error) {
	backups, err := backupSerials(ctx, queries)
	if err != nil {
		return nil, err
	}
	failed := make(map[string]Check)
	for serial := range backups {
		check, err := ReadCheck(ctx, queries, serial)
		if err != nil {
			return nil, err
		}
		if !check.CheckedAt.IsZero() && !check.Passed {
			failed[serial] = check
		}
	}
	return failed, nil
}

// CheckDueBackupsParams is what checking the backup drives needs.
type CheckDueBackupsParams struct {
	// Ctx bounds every check.
	Ctx context.Context
	// Queries reads the roles, the active jobs and the run caches, and holds
	// each drive's last check.
	Queries db.Querier
	// Registry holds the files namespaces of the attached drives.
	Registry vfs.Registry
	// EventBus carries backup_checked. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Now is when to judge a check's age. The zero time means time.Now.
	Now time.Time
}

// CheckDueBackupsResult is the drives that were checked.
type CheckDueBackupsResult struct {
	// Checked is the serials of the drives checked, sorted.
	Checked []string
}

// CheckDueBackups runs the check Verify runs (restic check, without reading
// every file's data) on the newest run of every attached backup drive that
// is due one: a run completed since its last check, or a last check
// [CheckEvery] old. It records the result per drive and publishes
// backup_checked. A drive that is away, holds no run, or has a backup or
// restore pending or running is left for a later pass and keeps its last
// result. A failure to run the check on one drive is logged and the next is
// tried; only failing to list the drives is returned.
func CheckDueBackups(params CheckDueBackupsParams) (CheckDueBackupsResult, error) {
	ctx := params.Ctx
	now := params.Now
	if now.IsZero() {
		now = time.Now()
	}
	backups, err := backupSerials(ctx, params.Queries)
	if err != nil {
		return CheckDueBackupsResult{}, err
	}
	result := CheckDueBackupsResult{Checked: []string{}}
	for _, serial := range slices.Sorted(maps.Keys(backups)) {
		checked, err := checkIfDue(params, serial, now)
		if err != nil {
			log.Printf("backup check %q: %v", serial, err)
		}
		if checked {
			result.Checked = append(result.Checked, serial)
		}
	}
	return result, nil
}

// checkIfDue checks one backup drive when it is attached, idle and due, and
// reports whether it did.
func checkIfDue(params CheckDueBackupsParams, serial string, now time.Time) (bool, error) {
	ctx := params.Ctx
	if _, err := files.FilesVFS(params.Registry, serial); err != nil {
		return false, nil
	}
	if _, err := params.Queries.GetActiveBackupJob(ctx, serial); err == nil {
		return false, nil
	} else if !errors.Is(err, sql.ErrNoRows) {
		return false, fmt.Errorf("read the active backup: %w", err)
	}
	if run, _ := restoringRun(ctx, params.Queries, serial); run != "" {
		return false, nil
	}
	if plan, _ := readSchedule(ctx, params.Queries, serial); plan.PausedByRestore {
		return false, nil
	}
	copies, err := DriveCopies(ctx, params.Queries, params.Registry, serial)
	if err != nil {
		return false, err
	}
	var newest time.Time
	for _, c := range copies {
		if c.CompletedAt.After(newest) {
			newest = c.CompletedAt
		}
	}
	if newest.IsZero() {
		return false, nil
	}
	last, err := ReadCheck(ctx, params.Queries, serial)
	if err != nil {
		return false, err
	}
	if !last.CheckedAt.IsZero() && !newest.After(last.CheckedAt) && now.Sub(last.CheckedAt) < CheckEvery {
		return false, nil
	}

	// restic check locks the repository for itself; a backup queued meanwhile
	// waits for it rather than failing on the lock.
	unlock, ok := tryLockDrive(serial)
	if !ok {
		return false, nil
	}
	defer unlock()
	verified, err := verifyBackup(VerifyBackupParams{Ctx: ctx, Registry: params.Registry, DeviceSerial: serial})
	if err != nil {
		return false, err
	}
	check := Check{CheckedAt: now, Run: verified.Run, Passed: verified.Passed()}
	if !check.Passed {
		log.Printf("backup check %q: run %q failed: missing %v, corrupted %v, errors %v",
			serial, verified.Run, verified.Missing, verified.Corrupted, verified.Errors)
	}
	value, err := json.Marshal(check)
	if err != nil {
		return false, err
	}
	if err := params.Queries.SetSetting(ctx, db.SetSettingParams{Key: checkKeyPrefix + serial, Value: string(value)}); err != nil {
		return false, fmt.Errorf("save the check of drive %q: %w", serial, err)
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupChecked,
			Data: eventbus.BackupChecked{DeviceSerial: serial, Passed: check.Passed},
		})
	}
	return true, nil
}

var (
	driveLocksMu sync.Mutex
	driveLocks   = map[string]chan struct{}{}
)

// driveLock is the in-process lock of one backup drive, held while its channel
// is full. Everything that runs a restic command taking a lock of its own on
// the drive's repository holds it: a backup with its prune, a check, a verify,
// a delete, and every restore. So a restic lock found when a backup starts was
// left by a dead process (#5183). Listing the runs takes neither lock.
func driveLock(serial string) chan struct{} {
	driveLocksMu.Lock()
	defer driveLocksMu.Unlock()
	lock, ok := driveLocks[serial]
	if !ok {
		lock = make(chan struct{}, 1)
		driveLocks[serial] = lock
	}
	return lock
}

// lockDrive waits for the drive's lock and returns its release, or ctx's error
// when ctx ends first: a job waiting behind a long backup can be canceled.
func lockDrive(ctx context.Context, serial string) (func(), error) {
	lock := driveLock(serial)
	select {
	case lock <- struct{}{}:
		return func() { <-lock }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// tryLockDrive takes the drive's lock when it is free.
func tryLockDrive(serial string) (func(), bool) {
	lock := driveLock(serial)
	select {
	case lock <- struct{}{}:
		return func() { <-lock }, true
	default:
		return nil, false
	}
}

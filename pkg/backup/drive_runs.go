package backup

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"slices"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// The failures a caller of [ListDriveRuns] or [DeleteRun] can fix.
var (
	// ErrBackupRoleRequired reports a drive without the snapshot-backup
	// role: only the drives snapshots are written to hold runs.
	ErrBackupRoleRequired error = serverutil.NewHttpError(http.StatusBadRequest, "backups are kept only on a drive with the snapshot-backup role")
	// ErrDriveBusy reports a backup drive that cannot be used yet: a delete,
	// a verify, and a vault, chat or library restore are refused while
	// anything else holds the drive's lock, and a delete also while a backup
	// onto the drive is pending or a restore is waiting to read the run.
	ErrDriveBusy error = serverutil.NewHttpError(http.StatusConflict, "the drive is busy; try again once the backup or restore finishes")
)

// ListDriveRunsParams names the backup drive whose runs to list.
type ListDriveRunsParams struct {
	Ctx context.Context
	// Queries reads the drive's role, which must be snapshot-backup.
	Queries db.Querier
	// Registry holds the drive's files namespace.
	Registry vfs.Registry
	// DeviceSerial is the backup drive, "" for built-in storage.
	DeviceSerial string
}

// ListDriveRunsResult is a backup drive's complete runs.
type ListDriveRunsResult struct {
	// Runs is newest first, and empty, never nil, on a drive with none.
	Runs []Run `json:"runs"`
}

// ListDriveRuns lists the complete runs on a backup drive, newest first.
func ListDriveRuns(params ListDriveRunsParams) (ListDriveRunsResult, error) {
	fsys, err := backupDrive(params.Ctx, params.Queries, params.Registry, params.DeviceSerial)
	if err != nil {
		return ListDriveRunsResult{}, err
	}
	runs, err := ListRuns(params.Ctx, fsys)
	if err != nil {
		return ListDriveRunsResult{}, err
	}
	now := time.Now()
	for i := range runs {
		runs[i].FutureDated = stampedAhead(runs[i], now)
	}
	return ListDriveRunsResult{Runs: runs}, nil
}

// DeleteRunParams names the run to delete.
type DeleteRunParams struct {
	Ctx context.Context
	// Queries reads the drive's role and its active jobs, and holds the
	// drive's run cache.
	Queries db.Querier
	// Registry holds the drive's files namespace.
	Registry vfs.Registry
	// EventBus carries backup_deleted. Nil publishes nothing.
	EventBus *eventbus.Bus
	// DeviceSerial is the backup drive, "" for built-in storage.
	DeviceSerial string
	// Run is the run name as [ListRuns] reports it.
	Run string
}

// DeleteRunResult reports the run that was deleted.
type DeleteRunResult struct {
	Run Run `json:"run"`
}

// DeleteRun permanently removes one snapshot via restic forget --prune,
// refreshes the drive's run cache, and publishes backup_deleted. It holds the
// drive's lock throughout, so a backup started meanwhile waits for the prune.
func DeleteRun(params DeleteRunParams) (DeleteRunResult, error) {
	ctx := params.Ctx
	fsys, err := backupDrive(ctx, params.Queries, params.Registry, params.DeviceSerial)
	if err != nil {
		return DeleteRunResult{}, err
	}
	if active := activeBackup(ctx, params.Queries, params.DeviceSerial); active != nil {
		return DeleteRunResult{}, fmt.Errorf("%w: backup job %s is writing to it", ErrDriveBusy, active.JobID)
	}
	unlock, ok := tryLockDrive(params.DeviceSerial)
	if !ok {
		return DeleteRunResult{}, ErrDriveBusy
	}
	defer unlock()
	runs, err := ListRuns(ctx, fsys)
	if err != nil {
		return DeleteRunResult{}, err
	}
	i := slices.IndexFunc(runs, func(r Run) bool { return r.Folder == params.Run })
	if params.Run == "" || i < 0 {
		return DeleteRunResult{}, ErrRunNotFound
	}
	if run, jobID := restoringRun(ctx, params.Queries, params.DeviceSerial); run == params.Run {
		return DeleteRunResult{}, fmt.Errorf("%w: restore job %d is reading this backup", ErrDriveBusy, jobID)
	}
	if err := removeRun(ctx, fsys, params.EventBus, params.DeviceSerial, runs[i]); err != nil {
		return DeleteRunResult{}, err
	}
	if _, err := RefreshRunCache(ctx, params.Queries, params.DeviceSerial, fsys); err != nil {
		log.Printf("delete backup %s: %v", params.Run, err)
	}
	return DeleteRunResult{Run: runs[i]}, nil
}

func backupDrive(ctx context.Context, queries db.Querier, registry vfs.Registry, serial string) (vfs.VFS, error) {
	if err := requireBackupRole(ctx, queries, serial); err != nil {
		return nil, err
	}
	return files.FilesVFS(registry, serial)
}

func requireBackupRole(ctx context.Context, queries db.Querier, serial string) error {
	role, err := queries.GetDeviceRole(ctx, serial)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && role != "snapshot-backup") {
		return ErrBackupRoleRequired
	}
	if err != nil {
		return fmt.Errorf("read the drive's role: %w", err)
	}
	return nil
}

func restoringRun(ctx context.Context, queries db.Querier, serial string) (string, int64) {
	row, err := queries.GetActiveRestoreJob(ctx, serial)
	if err != nil {
		return "", 0
	}
	var job RestoreJobParams
	if err := json.Unmarshal([]byte(row.Params), &job); err != nil {
		return "", 0
	}
	return job.Run, row.ID
}

func removeRun(ctx context.Context, fsys vfs.VFS, bus *eventbus.Bus, serial string, run Run) error {
	if err := currentResticRunner().Forget(ctx, fsys, run.SnapshotID, true); err != nil {
		return fmt.Errorf("delete backup %s: %w", run.Folder, err)
	}
	publishDeleted(bus, serial, run)
	return nil
}

// publishDeleted tells open clients a run is gone. A nil bus publishes nothing.
func publishDeleted(bus *eventbus.Bus, serial string, run Run) {
	if bus != nil {
		bus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupDeleted,
			Data: eventbus.BackupDeleted{DeviceSerial: serial, Run: run.Folder},
		})
	}
}

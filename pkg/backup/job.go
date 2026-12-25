package backup

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Kind is the jobutil kind snapshot backups are stored and registered under.
// The jobs table's per-target lock, idx_jobs_backup_target, spells it too.
const Kind = "snapshot-backup"

// detailInterval is how often a running backup saves its counts to its row.
// A change of phase is always saved.
const detailInterval = time.Second

// ErrBackupJobNotFound is returned for an id that is not a snapshot backup's.
var ErrBackupJobNotFound = errors.New("backup job not found")

// JobParams is what a snapshot backup job stores. The API hands a job's
// params to any signed-in client, so nothing secret goes here, and a snapshot
// needs nothing secret to run.
type JobParams struct {
	// TargetDeviceSerial is the device backed up onto. The per-target lock
	// reads it out of the stored params.
	TargetDeviceSerial string `json:"targetDeviceSerial"`
	// SourceSerials are the data drives the backup copies, built-in storage
	// as "". Empty is every data drive, which is what a job queued before
	// #3984 stored.
	SourceSerials []string `json:"sourceSerials,omitempty"`
}

// NewHandlerParams configures NewHandler.
type NewHandlerParams struct {
	// Database holds the job rows a running backup saves its counts to, and
	// the chat, vault and library tables it exports.
	Database *db.DatabaseSqlc
	// Storage lists the managed devices to copy from.
	Storage *storageutil.StorageService
	// Registry holds every attached device's files namespace, the target's
	// and the sources'.
	Registry vfs.Registry
	// EventBus carries the backup_* events. Nil publishes nothing.
	EventBus *eventbus.Bus
	// IOSemaphore throttles file copies to yield to interactive requests.
	IOSemaphore *iosemutil.Semaphore
	// Offsite reaches the off-site bucket for a job whose target is
	// [OffsiteSerial]; nil is [OpenOffsiteRepository].
	Offsite OffsiteOpener
	// DataDir is the Quark's data directory, where the off-site access keys'
	// machine key is; empty is storageutil.GetDataDir().
	DataDir string
	// Now is the clock an off-site copy's overnight window is judged from;
	// nil is time.Now.
	Now func() time.Time
}

// offsiteLane is the lane a copy to the off-site bucket runs in: a first
// upload takes nights, and a backup drive plugged in meanwhile must not wait
// behind it.
const offsiteLane = "offsite"

// NewHandler returns the jobutil Handler for Kind. Run looks the target and
// the sources up again, so it sees what is attached to the instance running
// it, copies every source onto the target, and saves its phase and counts to
// the job row as it goes, where [GetSnapshotBackupStatus] reads them from any
// instance.
//
// ponytail: one lane for the drives, so an instance runs one backup onto a
// drive at a time and a second drive's backup waits behind the first. Give it
// a lane per target if two backup drives ever need to fill at once. The
// off-site copy has a lane of its own ([offsiteLane]).
func NewHandler(params NewHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Lanes: map[string]int{"": 1, offsiteLane: 1},
		Lane: func(_ context.Context, raw json.RawMessage) (string, error) {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return "", fmt.Errorf("decode backup params: %w", err)
			}
			if job.TargetDeviceSerial == OffsiteSerial {
				return offsiteLane, nil
			}
			return "", nil
		},
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			return runSnapshotJob(ctx, params, raw, report)
		},
		Validate: func(raw json.RawMessage) error {
			var job JobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode backup params: %w", err)
			}
			return nil
		},
	}
}

func runSnapshotJob(ctx context.Context, params NewHandlerParams, raw json.RawMessage, report func(float64)) error {
	var jobParams JobParams
	if err := json.Unmarshal(raw, &jobParams); err != nil {
		return fmt.Errorf("decode backup params: %w", err)
	}
	// The off-site copy is the same snapshot written to a bucket: its runner
	// stands in for the drives', and how it ends is recorded for its status.
	var (
		target     vfs.VFS
		runner     ResticRunner
		targetName string
		finish     = func(err error) error { return err }
	)
	if jobParams.TargetDeviceSerial == OffsiteSerial {
		offsite, err := beginOffsiteRun(ctx, OffsiteParams{
			Ctx: ctx, Queries: params.Database.Queries, DataDir: params.DataDir, Open: params.Offsite, Now: params.Now,
		})
		if err != nil {
			return err
		}
		ctx, runner, target, targetName, finish = offsite.ctx, offsite.runner, offsite.target, offsiteTargetName, offsite.finish
	} else {
		// An empty serial is the internal drive. FilesVFS resolves it.
		fsys, err := files.FilesVFS(params.Registry, jobParams.TargetDeviceSerial)
		if err != nil {
			return ErrTargetNotManaged
		}
		target, targetName = fsys, driveName(driveNames(params.Storage), jobParams.TargetDeviceSerial)
	}
	backups, err := backupSerials(ctx, params.Database.Queries)
	if err != nil {
		return err
	}
	sources, err := gatherSourceDevices(params.Storage, params.Registry, backups, jobParams.TargetDeviceSerial, jobParams.SourceSerials)
	if err != nil {
		return fmt.Errorf("failed to gather sources: %w", err)
	}

	id := jobutil.JobID(ctx)
	var savedStatus BackupJobStatus
	var savedAt time.Time
	save := func(job *BackupJob) {
		report(job.Progress)
		if job.Status == savedStatus && time.Since(savedAt) < detailInterval {
			return
		}
		savedStatus, savedAt = job.Status, time.Now()
		detail, err := json.Marshal(job)
		if err == nil {
			// A canceled job still records the counts it stopped at.
			err = params.Database.Queries.UpdateJobDetail(context.WithoutCancel(ctx), db.UpdateJobDetailParams{
				Detail: string(detail),
				ID:     id,
			})
		}
		if err != nil {
			// A failed save must not abort the backup.
			log.Printf("snapshot backup: save progress of job %d: %v", id, err)
		}
	}

	return finish(SnapshotBackup(ctx, SnapshotBackupParams{
		TargetDeviceSerial: jobParams.TargetDeviceSerial,
		Job: &BackupJob{
			ID:                 strconv.FormatInt(id, 10),
			Status:             BackupStatusPending,
			TargetDeviceSerial: jobParams.TargetDeviceSerial,
			TargetName:         targetName,
		},
		Save:        save,
		EventBus:    params.EventBus,
		LiveDB:      params.Database.Db,
		IOSemaphore: params.IOSemaphore,
		Queries:     params.Database.Queries,
		Runner:      runner,
	}, sources, target))
}

// GetSnapshotBackupStatusParams names the backup job to read.
type GetSnapshotBackupStatusParams struct {
	Ctx     context.Context
	Queries db.Querier
	// JobID is the id [StartSnapshotBackup] returned.
	JobID string
}

// GetSnapshotBackupStatusResult carries the job as the storage page reads it.
type GetSnapshotBackupStatusResult struct {
	Job BackupJob
}

// GetSnapshotBackupStatus reads a backup's status from its job row, so any
// instance answers for a backup another one is running, and a backup cut off
// by a restart reads as pending until an instance runs it again. It returns ErrBackupJobNotFound for an id that
// is not a snapshot backup's.
func GetSnapshotBackupStatus(params GetSnapshotBackupStatusParams) (GetSnapshotBackupStatusResult, error) {
	id, err := strconv.ParseInt(params.JobID, 10, 64)
	if err != nil {
		return GetSnapshotBackupStatusResult{}, ErrBackupJobNotFound
	}
	row, err := params.Queries.GetJob(params.Ctx, id)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && row.Kind != Kind) {
		return GetSnapshotBackupStatusResult{}, ErrBackupJobNotFound
	}
	if err != nil {
		return GetSnapshotBackupStatusResult{}, fmt.Errorf("get backup job: %w", err)
	}

	// The detail is the job as the run last saved it. The row is the truth
	// about where the job stands, so it overrides everything it also holds.
	var job BackupJob
	_ = json.Unmarshal([]byte(row.Detail), &job) // "{}" before the first save
	var jobParams JobParams
	_ = json.Unmarshal([]byte(row.Params), &jobParams)
	phase := job.Status

	job.ID = params.JobID
	job.TargetDeviceSerial = jobParams.TargetDeviceSerial
	job.Progress = row.Progress
	job.ErrorMsg = ""
	job.CreatedAt = row.CreatedAt
	job.UpdatedAt = row.CreatedAt
	if row.StartedAt.Valid {
		job.UpdatedAt = row.StartedAt.Time
	}
	job.CompletedAt = nil
	if row.FinishedAt.Valid {
		job.UpdatedAt = row.FinishedAt.Time
		job.CompletedAt = &row.FinishedAt.Time
	}
	switch jobutil.Status(row.Status) {
	case jobutil.StatusPending:
		job.Status = BackupStatusPending
	case jobutil.StatusRunning:
		job.Status = BackupStatusCopying
		if phase == BackupStatusPruning {
			job.Status = BackupStatusPruning
		}
		if phase == "" || phase == BackupStatusPending || phase == BackupStatusScanning {
			job.Status = BackupStatusScanning
		}
	case jobutil.StatusCompleted:
		job.Status = BackupStatusCompleted
	case jobutil.StatusCanceled:
		job.Status = BackupStatusFailed
		job.ErrorMsg = "canceled"
	default:
		job.Status = BackupStatusFailed
		job.ErrorMsg = row.Error
	}
	return GetSnapshotBackupStatusResult{Job: job}, nil
}

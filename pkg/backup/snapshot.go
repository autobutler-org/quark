package backup

import (
	"context"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// SnapshotBackup backs up every source drive and the live database (when
// provided) into the encrypted restic repository on target. It saves progress
// to params.Job, refreshes the target drive's run cache on completion, and
// publishes backup lifecycle events on params.EventBus.
func SnapshotBackup(
	ctx context.Context,
	params SnapshotBackupParams,
	sources []SourceDevice,
	target vfs.VFS,
) error {
	job := params.Job
	now := time.Now()
	runner := runnerOrDefault(params.Runner)

	job.SourceNames = make([]string, len(sources))
	job.SourceDevices = make([]SourceDeviceProgress, len(sources))
	for i, src := range sources {
		job.SourceNames[i] = sourceName(src)
		job.SourceDevices[i] = SourceDeviceProgress{
			DeviceSerial: src.Serial,
			DeviceName:   src.Name,
		}
	}

	job.Status = BackupStatusScanning
	job.UpdatedAt = now
	params.save()

	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupStarted,
			Data: BackupProgressData{JobID: job.ID},
		})
	}

	// A check, verify, delete or restore holds the drive's lock while it runs;
	// wait it out.
	unlock, err := lockDrive(ctx, params.TargetDeviceSerial)
	if err != nil {
		return failJob(params, err)
	}
	defer unlock()

	folder, err := newRunFolder(ctx, runner, target, now)
	if err != nil {
		return failJob(params, fmt.Errorf("name the run: %w", err))
	}

	// Chat attachments go with the database whose rows name them.
	var dbDumpDir, dbFile, chatDir string
	if params.LiveDB != nil {
		chatDir = chatAttachmentsDir(runner.dataDir())
		// The drive's lock keeps this folder to one backup at a time.
		stagingDir := dbDumpStagingDir(runner.dataDir(), params.TargetDeviceSerial)
		var cleanup func()
		dbFile, cleanup, err = stageDatabaseDump(ctx, params.LiveDB, params.Queries, stagingDir)
		if err != nil {
			return failJob(params, err)
		}
		defer cleanup()
		dbDumpDir = stagingDir
	}

	job.Status = BackupStatusCopying
	job.UpdatedAt = time.Now()
	params.save()

	lastPublish := time.Time{}
	res, err := runner.Backup(ctx, target, ResticBackupRequest{
		RunFolder: folder,
		Sources:   sources,
		DBDumpDir: dbDumpDir,
		DBFile:    dbFile,

		ChatAttachmentsDir: chatDir,
		IOSem:              params.IOSemaphore,
		OnProgress: func(p ResticProgress) {
			job.TotalFiles = p.TotalFiles
			job.FilesCopied = p.FilesDone
			job.TotalBytes = p.TotalBytes
			job.BytesCopied = p.BytesDone
			job.Progress = p.PercentDone
			job.UpdatedAt = time.Now()
			params.save()

			if params.EventBus != nil && time.Since(lastPublish) > 500*time.Millisecond {
				params.EventBus.Publish(eventbus.Event{
					Kind: eventbus.EventBackupProgress,
					Data: BackupProgressData{
						JobID:       job.ID,
						Progress:    job.Progress,
						FilesCopied: job.FilesCopied,
						TotalFiles:  job.TotalFiles,
						BytesCopied: job.BytesCopied,
						TotalBytes:  job.TotalBytes,
						CurrentFile: p.CurrentFile,
					},
				})
				lastPublish = time.Now()
			}
		},
	})
	if errors.Is(err, ErrNotEnoughSpace) {
		log.Printf("snapshot backup: %v", err)
		name := job.TargetName
		if name == "" {
			name = "the backup drive"
		}
		err = fmt.Errorf("not enough space on %s for this backup: %w", name, ErrNotEnoughSpace)
	}
	if err != nil {
		return failJob(params, err)
	}
	expireOldRuns(ctx, params, runner, target, res.Run.SnapshotID)

	completedAt := res.Run.CompletedAt
	if completedAt.IsZero() {
		completedAt = time.Now()
	}
	// The drive opens on a replacement Quark only with its Backup Key slot.
	// The off-site bucket has a recovery key of its own ([SetOffsite]) and
	// no files directory to hold a descriptor.
	if params.TargetDeviceSerial != OffsiteSerial && target != nil {
		enrollBackupKeyLogged(ctx, runner, target, params.TargetDeviceSerial, completedAt)
	}
	job.TotalFiles = res.TotalFiles
	job.FilesCopied = res.FilesCopied
	job.FilesSkipped = res.FilesSkipped
	job.TotalBytes = res.TotalBytes
	job.BytesCopied = res.BytesCopied
	job.Status = BackupStatusCompleted
	job.CurrentSource = ""
	job.Progress = 1.0
	job.CompletedAt = &completedAt
	job.UpdatedAt = completedAt
	params.save()

	if params.Queries != nil {
		if _, err := refreshRunCache(ctx, runner, params.Queries, params.TargetDeviceSerial, target); err != nil {
			log.Printf("snapshot backup: %v", err)
		}
	}

	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupCompleted,
			Data: BackupProgressData{
				JobID:       job.ID,
				Progress:    1.0,
				FilesCopied: job.FilesCopied,
				TotalFiles:  job.TotalFiles,
				BytesCopied: job.BytesCopied,
				TotalBytes:  job.TotalBytes,
			},
		})
	}

	return nil
}

// expireOldRuns removes the runs the retention policy no longer keeps, still
// under the drive's lock, and publishes backup_deleted for each; the run cache
// is refreshed after. Nothing is expired while a file restore is pending or
// waiting for the lock: the run it was asked for must still be there. newID is the
// snapshot the backup made, which is always kept. A failure, or a clock too
// wrong to judge ages by, is logged: the backup itself succeeded.
func expireOldRuns(ctx context.Context, params SnapshotBackupParams, runner ResticRunner, target vfs.VFS, newID string) {
	if params.Queries == nil {
		return
	}
	if run, jobID := restoringRun(ctx, params.Queries, params.TargetDeviceSerial); run != "" {
		log.Printf("snapshot backup: restore job %d is waiting to read the drive; old backups are kept until the next backup", jobID)
		return
	}
	params.Job.Status = BackupStatusPruning
	params.Job.UpdatedAt = time.Now()
	params.save()
	removed, err := runner.ForgetExpired(ctx, target, newID)
	if err != nil {
		log.Printf("snapshot backup: remove old backups: %v", err)
	}
	for _, run := range removed {
		publishDeleted(params.EventBus, params.TargetDeviceSerial, run)
	}
}

func (p SnapshotBackupParams) save() {
	if p.Save != nil {
		p.Save(p.Job)
	}
}

func failJob(params SnapshotBackupParams, err error) error {
	now := time.Now()
	params.Job.Status = BackupStatusFailed
	params.Job.ErrorMsg = err.Error()
	params.Job.CompletedAt = &now
	params.Job.UpdatedAt = now
	params.save()

	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventBackupFailed,
			Data: BackupProgressData{JobID: params.Job.ID},
		})
	}
	return err
}

func hostDir(ctx context.Context, fsys vfs.VFS, dir string) (string, error) {
	hp, ok := fsys.(vfs.HostPather)
	if !ok {
		return "", errors.New("target device has no host directory")
	}
	return hp.HostPath(ctx, dir)
}

func sanitizeName(name string) string {
	var b strings.Builder
	for _, r := range name {
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|', 0:
			b.WriteRune('_')
		default:
			b.WriteRune(r)
		}
	}
	result := strings.TrimSpace(b.String())
	if len(result) > 200 {
		result = result[:200]
	}
	return result
}

package backup

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// DriveRestoreKind is the jobutil kind that copies a household's files from
// a backup drive onto the replacement Quark it was restored on.
const DriveRestoreKind = "drive-restore"

// ErrDriveRestoreUnplugged fails the copy while its backup drive is away. The
// text is shown to the user as it is; retrying the job once the drive is
// back carries on where it stopped.
var ErrDriveRestoreUnplugged = errors.New("the backup drive was unplugged while copying your files. Plug it back in to finish copying the rest")

// NewDriveRestoreHandlerParams configures [NewDriveRestoreHandler].
type NewDriveRestoreHandlerParams struct {
	Database    *db.DatabaseSqlc
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
	// DataDir overrides the Quark's data directory, where the Backup Key is.
	DataDir string
}

// NewDriveRestoreHandler returns the jobutil Handler for [DriveRestoreKind].
// The job is resumable: it never overwrites a file, so a run after a power
// cut or a pulled cable copies only what is still missing.
func NewDriveRestoreHandler(params NewDriveRestoreHandlerParams) jobutil.Handler {
	decode := func(raw json.RawMessage) (DriveRestoreJobParams, error) {
		var job DriveRestoreJobParams
		if err := json.Unmarshal(raw, &job); err != nil {
			return job, fmt.Errorf("decode restore params: %w", err)
		}
		return job, nil
	}
	return jobutil.Handler{
		Resumable: true,
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			job, err := decode(raw)
			if err != nil {
				return err
			}
			return copyDriveRestoreFiles(ctx, params, job, report)
		},
		Validate: func(raw json.RawMessage) error {
			_, err := decode(raw)
			return err
		},
	}
}

// copyDriveRestoreFiles streams each folder of the run out of the drive's
// repository into its target device, through the device's namespace and
// never over a file that is already there, then records the result.
func copyDriveRestoreFiles(ctx context.Context, params NewDriveRestoreHandlerParams, job DriveRestoreJobParams, report func(float64)) error {
	drive, err := files.FilesVFS(params.Registry, job.BackupSerial)
	if err != nil {
		return ErrDriveRestoreUnplugged
	}
	dataDir := params.DataDir
	if dataDir == "" {
		dataDir = storageutil.GetDataDir()
	}
	key, err := readBackupKey(dataDir)
	if err != nil {
		return fmt.Errorf("read the Backup Key: %w", err)
	}
	passwordFile, removePassword, err := backupKeyPasswordFile(dataDir, key)
	if err != nil {
		return err
	}
	defer removePassword()
	reader := currentResticRunner().ReadOnly(passwordFile)

	unlock, err := lockDrive(ctx, job.BackupSerial)
	if err != nil {
		return err
	}
	defer unlock()
	runs, err := reader.Snapshots(ctx, drive)
	if err != nil {
		return fmt.Errorf("open the backup drive: %w", err)
	}
	var run *Run
	for i := range runs {
		if runs[i].Folder == job.Run {
			run = &runs[i]
		}
	}
	if run == nil {
		return ErrRunNotFound
	}

	var copied, kept int
	var seen int64
	for _, folder := range job.Folders {
		dst, err := files.FilesVFS(params.Registry, folder.TargetSerial)
		if err != nil {
			return fmt.Errorf("restore %s: %w", folder.Folder, err)
		}
		err = reader.StreamFolder(ctx, drive, *run, folder.Folder, func(entry DriveRestoreEntry) error {
			if err := ctx.Err(); err != nil {
				return err
			}
			dstPath := entry.Path
			if folder.ToBuiltIn {
				dstPath = path.Join(folder.Folder, entry.Path)
			}
			if entry.IsDir {
				return dst.MkdirAll(ctx, dstPath)
			}
			wrote, err := writeRestoredFile(ctx, params.IOSemaphore, dst, dstPath, entry)
			if err != nil {
				return err
			}
			if wrote {
				copied++
				if params.EventBus != nil {
					params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dstPath, DeviceSerial: folder.TargetSerial})
				}
			} else {
				kept++
			}
			seen += entry.Size
			if report != nil && job.TotalBytes > 0 {
				report(min(float64(seen)/float64(job.TotalBytes), 1))
			}
			return nil
		})
		if err != nil {
			// The drive going away mid-copy unregisters its namespace.
			if _, gone := files.FilesVFS(params.Registry, job.BackupSerial); gone != nil && ctx.Err() == nil {
				return ErrDriveRestoreUnplugged
			}
			return fmt.Errorf("restore %s: %w", folder.Folder, err)
		}
	}
	// The chat's attachment ciphertext goes back beside the files, where the
	// restored chat rows name it.
	err = reader.StreamChatAttachments(ctx, drive, *run, func(entry DriveRestoreEntry) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if entry.IsDir {
			return nil
		}
		if err := writeRestoredChatAttachment(dataDir, entry); err != nil {
			return err
		}
		seen += entry.Size
		if report != nil && job.TotalBytes > 0 {
			report(min(float64(seen)/float64(job.TotalBytes), 1))
		}
		return nil
	})
	if err != nil {
		if _, gone := files.FilesVFS(params.Registry, job.BackupSerial); gone != nil && ctx.Err() == nil {
			return ErrDriveRestoreUnplugged
		}
		return fmt.Errorf("restore chat attachments: %w", err)
	}
	if report != nil {
		report(1)
	}
	return finishDriveRestore(ctx, params.Database, copied, kept)
}

// writeRestoredFile streams one file from the repository into dst and
// reports whether it wrote it. A file already at dstPath is kept.
func writeRestoredFile(ctx context.Context, ioSem *iosemutil.Semaphore, dst vfs.VFS, dstPath string, entry DriveRestoreEntry) (bool, error) {
	if _, err := dst.Stat(ctx, dstPath); err == nil {
		return false, nil
	} else if !errors.Is(err, vfs.ErrNotFound) {
		return false, fmt.Errorf("stat %s: %w", dstPath, err)
	}
	if ioSem != nil {
		if !ioSem.AcquireDefault(ctx) {
			return false, fmt.Errorf("restore: IO semaphore timeout copying %s", dstPath)
		}
		defer ioSem.Release()
	}
	if err := dst.MkdirAll(ctx, path.Dir(dstPath)); err != nil {
		return false, err
	}
	err := dst.Write(ctx, dstPath, entry.Content, vfs.WriteOptions{IfNoneMatch: "*", ExpectedSize: entry.Size})
	if errors.Is(err, vfs.ErrConflict) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("copy %s: %w", dstPath, err)
	}
	return true, nil
}

// finishDriveRestore records that every file is copied, and what the copy
// did, on the restore's settings row.
func finishDriveRestore(ctx context.Context, database *db.DatabaseSqlc, copied, kept int) error {
	if database == nil {
		return nil
	}
	state, err := ReadDriveRestoreState(ctx, database.Queries)
	if err != nil || state == nil {
		return err
	}
	now := time.Now().UTC()
	state.FinishedAt, state.FilesCopied, state.FilesKept = &now, copied, kept
	return writeDriveRestoreState(ctx, database.Queries, *state)
}

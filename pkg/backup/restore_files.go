package backup

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"path"
	"sort"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// RestoreKind is the jobutil kind a restore of files from a snapshot drive
// runs under. One restore runs at a time.
const RestoreKind = "snapshot-restore"

// The failures a caller of [StartRestoreFiles] can fix.
var (
	// ErrRestoreRoleRequired reports a drive without the snapshot-backup
	// role: files are restored only from the drive snapshots are written to.
	ErrRestoreRoleRequired = errors.New("files are restored only from a drive with the snapshot-backup role")
	// ErrNoSnapshot reports a drive that holds no complete run, or a run
	// that holds no device's folder.
	ErrNoSnapshot = errors.New("the drive holds no snapshot of any device")
	// ErrRestoreDevicesMissing reports a snapshot whose every device is
	// gone, when built-in storage was not chosen to take their files.
	ErrRestoreDevicesMissing = errors.New("the drives these files came from are not attached; restore them to built-in storage instead")
)

// RestoreFolder is one device's folder in a run and where its files go back
// to.
type RestoreFolder struct {
	// Folder is the device's folder in the run: "Built-in storage", or the
	// drive's name and the first 8 characters of its serial, as
	// "Photos (USB 90C82C65)".
	Folder string `json:"folder"`
	// TargetSerial is the device the files go back onto, "" for built-in
	// storage.
	TargetSerial string `json:"targetSerial"`
	// ToBuiltIn is set when the device the files came from is gone. They go
	// into a folder of the same name on built-in storage, beside its own.
	ToBuiltIn bool `json:"toBuiltIn"`
}

// RestoreJobParams is what a restore job stores. Nothing secret goes here.
type RestoreJobParams struct {
	BackupSerial string `json:"backupSerial"`
	// Run is the run name to restore.
	Run     string          `json:"run"`
	Folders []RestoreFolder `json:"folders"`
}

// StartRestoreFilesParams asks for the files a snapshot holds to go back.
type StartRestoreFilesParams struct {
	Ctx              context.Context
	Queries          db.Querier
	Registry         vfs.Registry
	Queue            *jobutil.Queue
	UserID           int64
	BackupSerial     string
	Storage          *storageutil.StorageService
	MissingToBuiltIn bool
	Run              string
}

// StartRestoreFilesResult is the restore that was queued.
type StartRestoreFilesResult struct {
	JobID   string          `json:"jobId"`
	Run     string          `json:"run"`
	Folders []RestoreFolder `json:"folders"`
	Missing []string        `json:"missing"`
}

// StartRestoreFiles matches each drive in a snapshot run to the device it was
// copied from and queues a restore job.
func StartRestoreFiles(params StartRestoreFilesParams) (StartRestoreFilesResult, error) {
	ctx := params.Ctx
	role, err := params.Queries.GetDeviceRole(ctx, params.BackupSerial)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && role != "snapshot-backup") {
		return StartRestoreFilesResult{}, ErrRestoreRoleRequired
	}
	if err != nil {
		return StartRestoreFilesResult{}, fmt.Errorf("read the drive's role: %w", err)
	}
	drive, err := files.FilesVFS(params.Registry, params.BackupSerial)
	if err != nil {
		return StartRestoreFilesResult{}, err
	}
	run, err := resolveRun(ctx, drive, params.Run)
	if err != nil {
		return StartRestoreFilesResult{}, err
	}

	devices := vfs.FilesNamespaces(params.Registry)
	result := StartRestoreFilesResult{Run: run.Folder, Folders: []RestoreFolder{}, Missing: []string{}}
	for _, d := range run.Drives {
		_, attached := devices[d.Serial]
		switch {
		case attached && d.Serial == params.BackupSerial:
			// The snapshot drive's own files, from before it took the role.
		case attached:
			result.Folders = append(result.Folders, RestoreFolder{Folder: d.Folder, TargetSerial: d.Serial})
		case params.MissingToBuiltIn:
			result.Folders = append(result.Folders, RestoreFolder{Folder: d.Folder, ToBuiltIn: true})
		default:
			result.Missing = append(result.Missing, d.Folder)
		}
	}
	sort.Slice(result.Folders, func(i, j int) bool { return result.Folders[i].Folder < result.Folders[j].Folder })
	sort.Strings(result.Missing)
	if len(result.Folders) == 0 {
		if len(result.Missing) > 0 {
			return result, ErrRestoreDevicesMissing
		}
		return result, ErrNoSnapshot
	}

	queued, err := params.Queue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   RestoreKind,
		Name:   restoreJobName(driveNames(params.Storage), params.BackupSerial),
		Params: RestoreJobParams{BackupSerial: params.BackupSerial, Run: run.Folder, Folders: result.Folders},
		UserID: params.UserID,
	})
	if err != nil {
		return StartRestoreFilesResult{}, fmt.Errorf("queue the restore: %w", err)
	}
	result.JobID = strconv.FormatInt(queued.Job.ID, 10)
	return result, nil
}

// RestoreFilesParams is a restore to run.
type RestoreFilesParams struct {
	Ctx          context.Context
	Registry     vfs.Registry
	BackupSerial string
	Run          string
	Folders      []RestoreFolder
	EventBus     *eventbus.Bus
	IOSemaphore  *iosemutil.Semaphore
	Report       func(float64)
}

// RestoreFilesResult counts what a restore did.
type RestoreFilesResult struct {
	FilesCopied int
	// FilesKept is the files left as they are, because the target already
	// has a file at that path. A restore never overwrites.
	FilesKept   int
	BytesCopied int64
}

// RestoreFiles extracts each folder's files from the restic snapshot back onto
// its target device without overwriting existing files. It waits for the
// drive's lock and holds it until the last file is copied.
func RestoreFiles(params RestoreFilesParams) (RestoreFilesResult, error) {
	ctx := params.Ctx
	drive, err := files.FilesVFS(params.Registry, params.BackupSerial)
	if err != nil {
		return RestoreFilesResult{}, err
	}
	unlock, err := lockDrive(ctx, params.BackupSerial)
	if err != nil {
		return RestoreFilesResult{}, err
	}
	defer unlock()
	run, err := resolveRun(ctx, drive, params.Run)
	if err != nil {
		return RestoreFilesResult{}, err
	}
	return currentResticRunner().RestoreFiles(ctx, drive, ResticRestoreFilesRequest{
		Run:      run,
		Folders:  params.Folders,
		Registry: params.Registry,
		EventBus: params.EventBus,
		IOSem:    params.IOSemaphore,
		Report:   params.Report,
	})
}

func restoreVFSFile(ctx context.Context, ioSem *iosemutil.Semaphore, src vfs.VFS, srcPath string, dst vfs.VFS, dstPath string) (bool, int64, error) {
	if _, err := dst.Stat(ctx, dstPath); err == nil {
		return false, 0, nil
	} else if !errors.Is(err, vfs.ErrNotFound) {
		return false, 0, fmt.Errorf("stat %s: %w", dstPath, err)
	}
	if ioSem != nil {
		if !ioSem.AcquireDefault(ctx) {
			return false, 0, fmt.Errorf("restore: IO semaphore timeout copying %s", srcPath)
		}
		defer ioSem.Release()
	}
	info, err := src.Stat(ctx, srcPath)
	if err != nil {
		return false, 0, err
	}
	if err := dst.MkdirAll(ctx, path.Dir(dstPath)); err != nil {
		return false, 0, err
	}
	err = vfs.CopyBetween(ctx, src, srcPath, dst, dstPath, vfs.CopyOptions{IfNoneMatch: "*"})
	if errors.Is(err, vfs.ErrConflict) {
		return false, 0, nil
	}
	if err != nil {
		return false, 0, fmt.Errorf("copy %s: %w", srcPath, err)
	}
	return true, info.Size, nil
}

// NewRestoreHandlerParams configures [NewRestoreHandler].
type NewRestoreHandlerParams struct {
	Registry    vfs.Registry
	EventBus    *eventbus.Bus
	IOSemaphore *iosemutil.Semaphore
}

// NewRestoreHandler returns the jobutil Handler for [RestoreKind].
func NewRestoreHandler(params NewRestoreHandlerParams) jobutil.Handler {
	return jobutil.Handler{
		Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
			var job RestoreJobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode restore params: %w", err)
			}
			_, err := RestoreFiles(RestoreFilesParams{
				Ctx:          ctx,
				Registry:     params.Registry,
				BackupSerial: job.BackupSerial,
				Run:          job.Run,
				Folders:      job.Folders,
				EventBus:     params.EventBus,
				IOSemaphore:  params.IOSemaphore,
				Report:       report,
			})
			return err
		},
		Validate: func(raw json.RawMessage) error {
			var job RestoreJobParams
			if err := json.Unmarshal(raw, &job); err != nil {
				return fmt.Errorf("decode restore params: %w", err)
			}
			return nil
		},
	}
}

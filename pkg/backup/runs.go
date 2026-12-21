package backup

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// BackupsDir is the folder at the root of a backup drive that holds the restic
// repository. Every source backup excludes it so a drive's own backups are
// never archived as user files.
const BackupsDir = storageutil.BackupsDir

// runFolderLayout names a run after the minute it started in local time.
const runFolderLayout = "2006-01-02 15.04"

// builtInFolder is the display folder name for built-in storage in a run.
const builtInFolder = "Built-in storage"

var (
	// ErrRunNotFound reports a run the drive holds no complete backup under.
	ErrRunNotFound error = serverutil.NewHttpError(http.StatusNotFound, "the drive holds no complete backup of that name")
	// ErrNoManifest reports verifying a drive with no completed backup yet.
	ErrNoManifest = errors.New("nothing to verify yet: back up onto this drive first")
)

// ListRuns returns the complete restic snapshots on fsys, newest first.
// A drive with no repository yet returns an empty slice.
func ListRuns(ctx context.Context, fsys vfs.VFS) ([]Run, error) {
	return currentResticRunner().Snapshots(ctx, fsys)
}

// resolveRun returns the run named folder (or matching snapshot ID) on fsys,
// or the newest run when folder is empty. A drive with no snapshots returns
// [ErrNoSnapshot]; an unknown name returns [ErrRunNotFound].
func resolveRun(ctx context.Context, fsys vfs.VFS, folder string) (Run, error) {
	runs, err := ListRuns(ctx, fsys)
	if err != nil {
		return Run{}, err
	}
	if len(runs) == 0 {
		return Run{}, ErrNoSnapshot
	}
	if folder == "" {
		return runs[0], nil
	}
	for _, run := range runs {
		if run.Folder == folder || (run.SnapshotID != "" && run.SnapshotID == folder) {
			return run, nil
		}
	}
	return Run{}, ErrRunNotFound
}

// newRunFolder names a new run starting at now, appending " (2)", " (3)", ...
// when a snapshot on target already uses that folder name.
func newRunFolder(ctx context.Context, runner ResticRunner, target vfs.VFS, now time.Time) (string, error) {
	existing, err := runner.Snapshots(ctx, target)
	if err != nil {
		return "", err
	}
	taken := make(map[string]bool, len(existing))
	for _, r := range existing {
		taken[r.Folder] = true
	}
	base := now.Format(runFolderLayout)
	for n := 1; ; n++ {
		folder := base
		if n > 1 {
			folder = fmt.Sprintf("%s (%d)", base, n)
		}
		if !taken[folder] {
			return folder, nil
		}
	}
}

// VerifyBackupParams names the device whose snapshot backup to check.
type VerifyBackupParams struct {
	Ctx context.Context
	// Registry holds the device's files namespace.
	Registry vfs.Registry
	// DeviceSerial is the device holding the backup.
	DeviceSerial string
	// Full checks all pack data (restic check --read-data); otherwise checks
	// repository structure and metadata.
	Full bool
	// Run is the run to verify. Empty is the newest complete run.
	Run string
}

// VerifyBackup checks repository and snapshot integrity via restic check,
// holding the drive's lock. A drive in use is [ErrDriveBusy].
func VerifyBackup(params VerifyBackupParams) (*VerifyResult, error) {
	unlock, ok := tryLockDrive(params.DeviceSerial)
	if !ok {
		return nil, ErrDriveBusy
	}
	defer unlock()
	return verifyBackup(params)
}

// verifyBackup is [VerifyBackup] for a caller holding the drive's lock.
func verifyBackup(params VerifyBackupParams) (*VerifyResult, error) {
	fsys, err := files.FilesVFS(params.Registry, params.DeviceSerial)
	if err != nil {
		return nil, err
	}
	run, err := resolveRun(params.Ctx, fsys, params.Run)
	if errors.Is(err, ErrNoSnapshot) {
		return nil, ErrNoManifest
	}
	if err != nil {
		return nil, err
	}
	result, err := currentResticRunner().Check(params.Ctx, fsys, ResticCheckRequest{
		Run:  run,
		Full: params.Full,
	})
	if err != nil {
		return nil, err
	}
	result.Run = run.Folder
	return result, nil
}

// walkBackedUp walks fsys while also visiting kept photo originals
// (storageutil.OriginalsDirName) that normal listings hide.
func walkBackedUp(ctx context.Context, fsys vfs.VFS, root string, visit vfs.WalkFunc) error {
	if err := visitOriginals(ctx, fsys, root, visit); err != nil {
		if errors.Is(err, fs.SkipAll) {
			return nil
		}
		return err
	}
	return vfs.Walk(ctx, fsys, root, func(fi vfs.FileInfo) error {
		if err := visit(fi); err != nil || !fi.IsDir {
			return err
		}
		return visitOriginals(ctx, fsys, fi.Path, visit)
	})
}

func visitOriginals(ctx context.Context, fsys vfs.VFS, dir string, visit vfs.WalkFunc) error {
	originals := path.Join(dir, storageutil.OriginalsDirName)
	entries, err := fsys.List(ctx, originals, nil)
	if err != nil {
		return nil
	}
	info, err := fsys.Stat(ctx, originals)
	if err != nil || !info.IsDir {
		return nil
	}
	info.Path = originals
	if err := visit(info); err != nil {
		if errors.Is(err, fs.SkipDir) {
			return nil
		}
		return err
	}
	slices.SortFunc(entries, func(a, b vfs.FileInfo) int { return strings.Compare(a.Name, b.Name) })
	for _, entry := range entries {
		if entry.IsDir {
			continue
		}
		entry.Path = path.Join(originals, entry.Name)
		if err := visit(entry); err != nil && !errors.Is(err, fs.SkipDir) {
			return err
		}
	}
	return nil
}

// skipBackupsDir leaves a source's backups/ folder out of a walk.
func skipBackupsDir(fi vfs.FileInfo) error {
	if fi.IsDir && storageutil.IsBackupPath(fi.Path) {
		return fs.SkipDir
	}
	return nil
}

// driveDirName is a source drive's display folder name in a run.
func driveDirName(name, serial string) string {
	if serial == "" {
		return builtInFolder
	}
	safe := sanitizeName(name)
	if safe == "" {
		safe = "Drive"
	}
	return fmt.Sprintf("%s (USB %s)", safe, sanitizeName(serial[:min(len(serial), 8)]))
}

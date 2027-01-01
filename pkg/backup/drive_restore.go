package backup

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"

	"crypto/hkdf"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// A replacement Quark, one with no account yet, restores a whole household
// from a backup drive the old Quark wrote
// (docs/design/backup-drive-restore.md). The drive is only ever read: it is
// found by the files on it, opened with the household's Backup Key through
// [ResticReader], and checked in full before a row or a file is written
// here. [InspectDriveRestore] is that check and the summary a person
// confirms; [StartDriveRestore] makes it again, restores the database in one
// transaction, and queues the [DriveRestoreKind] job that copies the files.

// The kinds of drive [ListRestoreDrives] reports.
const (
	// DriveRestorable holds a repository with a Backup Key slot.
	DriveRestorable = "restorable"
	// DriveNoBackupKey holds a repository only the Quark that wrote it can
	// open: it was last backed up before Backup Keys.
	DriveNoBackupKey = "no-backup-key"
	// DriveLegacyBackup holds the folder backups from before restic.
	DriveLegacyBackup = "legacy"
)

// The codes a [DriveRestoreRefusal] carries. The app picks its words by them.
const (
	RefusalAlreadySetUp     = "already_set_up"
	RefusalInvalidKey       = "invalid_backup_key"
	RefusalWrongKey         = "wrong_backup_key"
	RefusalDriveNotFound    = "drive_not_found"
	RefusalNoBackupKey      = "no_backup_key"
	RefusalLegacyBackup     = "legacy_backup"
	RefusalNoCompleteBackup = "no_complete_backup"
	RefusalUnreadable       = "backup_unreadable"
	RefusalNewerVersion     = "backup_from_newer_version"
	RefusalNotEnoughSpace   = "not_enough_space"
)

// DriveRestoreRefusal is a restore turned away before anything was written,
// here or on the drive. Message is plain words for the person at the welcome
// screen.
type DriveRestoreRefusal struct {
	Status  int    `json:"-"`
	Code    string `json:"code"`
	Message string `json:"error"`
	// RequiredQuarkVersion is the release that made a backup this build is
	// too old for, "" when the backup does not say.
	RequiredQuarkVersion string `json:"requiredQuarkVersion,omitempty"`
	// NeededBytes and FreeBytes say how far a backup is from fitting.
	NeededBytes int64 `json:"neededBytes,omitempty"`
	FreeBytes   int64 `json:"freeBytes,omitempty"`
	// EarlierRuns are the other backups on the drive, for one that could not
	// be read.
	EarlierRuns []DriveRestoreRun `json:"earlierRuns,omitempty"`
}

func (e *DriveRestoreRefusal) Error() string { return e.Message }

// HTTPStatus is the status a handler answers the refusal with.
func (e *DriveRestoreRefusal) HTTPStatus() int { return e.Status }

func refuse(status int, code, message string) *DriveRestoreRefusal {
	return &DriveRestoreRefusal{Status: status, Code: code, Message: message}
}

const driveUnchanged = " Your backup drive has not been changed."

// DriveRestoreDeps is what looking at and restoring from a backup drive
// needs.
type DriveRestoreDeps struct {
	Database *db.DatabaseSqlc
	// DBConfig is how to reach the database Database is a pool on; the
	// restore stages the dump beside it.
	DBConfig db.Config
	Registry vfs.Registry
	Storage  *storageutil.StorageService
	// DataDir overrides the Quark's data directory, where the Backup Key is
	// kept.
	DataDir string
}

func (d DriveRestoreDeps) dataDir() string {
	if d.DataDir != "" {
		return d.DataDir
	}
	return storageutil.GetDataDir()
}

// requireUninitialized refuses once the Quark has an account.
func (d DriveRestoreDeps) requireUninitialized(ctx context.Context) error {
	accounts, err := d.Database.Queries.CountUsers(ctx)
	if err != nil {
		return fmt.Errorf("count the accounts: %w", err)
	}
	if accounts > 0 {
		return refuse(http.StatusConflict, RefusalAlreadySetUp,
			"This Quark is already set up, so a backup drive cannot replace what is on it.")
	}
	return nil
}

// DriveRestoreDrive is a backup drive a replacement Quark found. Everything
// here is read from the drive without its key, so it is a hint: it names no
// one, and the restore reads it all again from inside the repository.
type DriveRestoreDrive struct {
	Serial string `json:"serial"`
	Name   string `json:"name"`
	// Kind is restorable, no-backup-key or legacy.
	Kind string `json:"kind"`
	// LastBackupAt is when the drive says it was last backed up onto.
	LastBackupAt *time.Time `json:"lastBackupAt,omitempty"`
	// QuarkVersion is the release the drive says wrote it.
	QuarkVersion string `json:"quarkVersion,omitempty"`
}

// classifyBackupDrive reads what kind of backup drive fsys is, "" when it is
// not one, without writing to it.
func classifyBackupDrive(ctx context.Context, fsys vfs.VFS) (string, *driveDescriptor) {
	if _, err := fsys.Stat(ctx, resticConfigPath); err == nil {
		desc := readDriveDescriptor(ctx, fsys)
		keys, _ := fsys.List(ctx, path.Join(ResticRepoDir, "keys"), &vfs.ListFilter{SkipFolderSizes: true})
		if (desc != nil && desc.HasBackupKey) || len(keys) >= 2 {
			return DriveRestorable, desc
		}
		return DriveNoBackupKey, desc
	}
	if _, err := fsys.Stat(ctx, legacyManifestName); err == nil {
		return DriveLegacyBackup, nil
	}
	runs, _ := fsys.List(ctx, BackupsDir, &vfs.ListFilter{SkipFolderSizes: true})
	for _, run := range runs {
		if !run.IsDir {
			continue
		}
		if _, err := fsys.Stat(ctx, path.Join(BackupsDir, strings.TrimSuffix(run.Name, "/"), legacyManifestName)); err == nil {
			return DriveLegacyBackup, nil
		}
	}
	return "", nil
}

// legacyManifestName is the manifest of a folder backup from before restic.
const legacyManifestName = "backup_manifest.json"

// ListRestoreDrives lists the attached USB drives that hold a Quark's
// backups, by name. It reads and never writes, and refuses once the Quark
// has an account.
func ListRestoreDrives(ctx context.Context, deps DriveRestoreDeps) ([]DriveRestoreDrive, error) {
	if err := deps.requireUninitialized(ctx); err != nil {
		return nil, err
	}
	names := driveNames(deps.Storage)
	namespaces := vfs.FilesNamespaces(deps.Registry)
	drives := []DriveRestoreDrive{}
	for _, serial := range slices.Sorted(maps.Keys(namespaces)) {
		if serial == "" {
			continue
		}
		kind, desc := classifyBackupDrive(ctx, namespaces[serial])
		if kind == "" {
			continue
		}
		drive := DriveRestoreDrive{Serial: serial, Name: driveName(names, serial), Kind: kind}
		if desc != nil {
			drive.QuarkVersion = desc.QuarkVersion
			if !desc.LastBackupAt.IsZero() {
				drive.LastBackupAt = &desc.LastBackupAt
			}
		}
		drives = append(drives, drive)
	}
	return drives, nil
}

// DriveRestoreRequest names the drive, the Backup Key as typed, and the
// choices a person made.
type DriveRestoreRequest struct {
	Serial    string
	BackupKey string
	// Run is the backup to restore; empty is the newest.
	Run string
	// MissingToBuiltIn copies the files of a drive that is not attached into
	// a folder of its name on built-in storage. Otherwise they are left on
	// the backup drive for later.
	MissingToBuiltIn bool
}

// DriveRestoreRun is one backup on the drive.
type DriveRestoreRun struct {
	Run         string    `json:"run"`
	CompletedAt time.Time `json:"completedAt"`
}

// Where a drive's files in the backup go.
const (
	// FolderToSameDrive puts them back on the drive they came from.
	FolderToSameDrive = "same-drive"
	// FolderToBuiltIn puts a missing drive's files in a folder on built-in
	// storage.
	FolderToBuiltIn = "built-in"
	// FolderLeftOut leaves a missing drive's files on the backup drive.
	FolderLeftOut = "left-out"
)

// DriveRestoreFolder is one drive the backup holds and where its files go.
type DriveRestoreFolder struct {
	// Folder is the drive's folder in the backup, as [RestoreFolder] has it.
	Folder string `json:"folder"`
	Name   string `json:"name"`
	Serial string `json:"serial"`
	// SizeBytes is the logical size of its files.
	SizeBytes int64 `json:"sizeBytes"`
	// Attached is whether the drive is plugged into this Quark.
	Attached bool `json:"attached"`
	// Target is same-drive, built-in or left-out.
	Target string `json:"target"`
}

// DriveRestoreSummary is what a person confirms before the restore: read
// from inside the unlocked repository, with nothing written yet.
type DriveRestoreSummary struct {
	Serial    string `json:"serial"`
	DriveName string `json:"driveName"`
	// Run is the backup that will be restored, and BackupAt when it was made.
	Run      string    `json:"run"`
	BackupAt time.Time `json:"backupAt"`
	// Runs are every backup on the drive, newest first.
	Runs []DriveRestoreRun `json:"runs"`
	// Accounts counts the accounts that come back; Admins names the admins
	// among them.
	Accounts int64    `json:"accounts"`
	Admins   []string `json:"admins"`
	// Folders are the drives the backup holds.
	Folders []DriveRestoreFolder `json:"folders"`
	// RestoreBytes is the size of the files that will be copied.
	RestoreBytes int64 `json:"restoreBytes"`
}

// preparedDriveRestore is a drive unlocked and checked in full.
type preparedDriveRestore struct {
	summary DriveRestoreSummary
	run     Run
	key     []byte
	dumpDir string
	cleanup func()
}

// InspectDriveRestore unlocks the drive with the Backup Key and checks the
// backup in full, read-only: the key opens it, the database dump is whole
// and bound to the household it holds, this build can read its schema, an
// admin can sign in afterward, and the files fit. Nothing is written to the
// drive or to this Quark's tables. Every refusal is a
// [*DriveRestoreRefusal].
func InspectDriveRestore(ctx context.Context, deps DriveRestoreDeps, req DriveRestoreRequest) (DriveRestoreSummary, error) {
	prepared, err := prepareDriveRestore(ctx, deps, req)
	if err != nil {
		return DriveRestoreSummary{}, err
	}
	prepared.cleanup()
	return prepared.summary, nil
}

func prepareDriveRestore(ctx context.Context, deps DriveRestoreDeps, req DriveRestoreRequest) (_ *preparedDriveRestore, err error) {
	if err := deps.requireUninitialized(ctx); err != nil {
		return nil, err
	}
	key, err := ParseBackupKey(req.BackupKey)
	if err != nil {
		return nil, refuse(http.StatusBadRequest, RefusalInvalidKey,
			"A Backup Key is 16 words. Check each word and try again.")
	}
	drive, err := files.FilesVFS(deps.Registry, req.Serial)
	if err != nil || req.Serial == "" {
		return nil, refuse(http.StatusNotFound, RefusalDriveNotFound,
			"That backup drive is not plugged in. Plug it in and try again.")
	}
	switch kind, _ := classifyBackupDrive(ctx, drive); kind {
	case DriveRestorable:
	case DriveNoBackupKey:
		return nil, refuse(http.StatusConflict, RefusalNoBackupKey,
			"This backup drive was made before Backup Keys were set up, so only the Quark that made it can open it.")
	case DriveLegacyBackup:
		return nil, refuse(http.StatusConflict, RefusalLegacyBackup,
			"This drive holds an older kind of backup that cannot restore a whole Quark. Your files are still on the drive and can be copied with a computer.")
	default:
		return nil, refuse(http.StatusNotFound, RefusalDriveNotFound, "This drive does not hold a Quark backup.")
	}

	dataDir := deps.dataDir()
	passwordFile, removePassword, err := backupKeyPasswordFile(dataDir, key)
	if err != nil {
		return nil, err
	}
	defer removePassword()
	reader := currentResticRunner().ReadOnly(passwordFile)

	unlock, err := lockDrive(ctx, req.Serial)
	if err != nil {
		return nil, err
	}
	defer unlock()
	runs, err := reader.Snapshots(ctx, drive)
	if errors.Is(err, ErrDriveRestoreWrongKey) {
		return nil, refuse(http.StatusUnauthorized, RefusalWrongKey,
			"Those words did not open this backup drive. Check each word, and make sure you are using the Backup Key rather than a password or an account's recovery phrase.")
	}
	if err != nil {
		return nil, fmt.Errorf("list the backups on the drive: %w", err)
	}
	// A backup that was cut short left no run; one without the database
	// cannot bring a Quark back.
	runs = slices.DeleteFunc(runs, func(r Run) bool { return r.DBFile == "" })
	if len(runs) == 0 {
		return nil, refuse(http.StatusConflict, RefusalNoCompleteBackup,
			"This drive was set up as a backup drive, but no backup finished on it. Try another backup drive.")
	}
	run := runs[0]
	if req.Run != "" {
		at := slices.IndexFunc(runs, func(r Run) bool { return r.Folder == req.Run })
		if at < 0 {
			return nil, refuse(http.StatusNotFound, RefusalNoCompleteBackup, "That backup is no longer on the drive.")
		}
		run = runs[at]
	}
	summary := DriveRestoreSummary{
		Serial: req.Serial, DriveName: driveName(driveNames(deps.Storage), req.Serial),
		Run: run.Folder, BackupAt: run.CompletedAt,
		Runs: make([]DriveRestoreRun, len(runs)), Admins: []string{}, Folders: []DriveRestoreFolder{},
	}
	for i, r := range runs {
		summary.Runs[i] = DriveRestoreRun{Run: r.Folder, CompletedAt: r.CompletedAt}
	}
	unreadable := func(cause error) error {
		refusal := refuse(http.StatusUnprocessableEntity, RefusalUnreadable,
			"This backup could not be read cleanly. Choose an earlier backup from this drive, or try your other backup drive.")
		refusal.EarlierRuns = slices.DeleteFunc(slices.Clone(summary.Runs), func(r DriveRestoreRun) bool { return r.Run == run.Folder })
		return errors.Join(refusal, cause)
	}

	dumpDir, removeDump, err := privateTempDir(dataDir)
	if err != nil {
		return nil, err
	}
	defer func() {
		if err != nil {
			removeDump()
		}
	}()
	dbFile, err := reader.DumpDB(ctx, drive, run, dumpDir)
	if err != nil {
		return nil, unreadable(err)
	}
	dump, err := db.InspectDriveRestoreDump(ctx, deps.DBConfig, path.Join(dumpDir, dbFile))
	var newer *db.DriveRestoreNewerError
	switch {
	case errors.As(err, &newer):
		message := "This backup was made by a newer version of Quark. Update this Quark first, then try restoring again."
		if run.quarkVersion != "" {
			message = "This backup was made by a newer version of Quark (version " + run.quarkVersion +
				"). Update this Quark first, then try restoring again."
		}
		refusal := refuse(http.StatusConflict, RefusalNewerVersion, message+driveUnchanged)
		refusal.RequiredQuarkVersion = run.quarkVersion
		return nil, refusal
	case errors.Is(err, db.ErrDriveRestoreUnreadable):
		return nil, unreadable(err)
	case err != nil:
		return nil, err
	}
	// The dump vouches for itself: its binding is keyed from the salt secret
	// it carries, so a dump cut short or swapped inside the snapshot fails,
	// and restic has already authenticated the snapshot under the Backup Key.
	if err := checkDumpSelfBinding(dumpDir, dbFile, dump.AuthSaltSecret); err != nil {
		return nil, unreadable(err)
	}
	if len(dump.Admins) == 0 {
		return nil, unreadable(errors.New("the backup holds no admin who could sign in"))
	}
	summary.Accounts, summary.Admins = dump.Accounts, dump.Admins

	sizes, err := reader.FolderSizes(ctx, drive, run)
	if err != nil {
		return nil, unreadable(err)
	}
	attached := vfs.FilesNamespaces(deps.Registry)
	needed := map[string]int64{}
	for _, d := range run.Drives {
		if d.Serial == req.Serial && d.Serial != "" {
			continue // the backup drive's own files, from before it was one
		}
		folder := DriveRestoreFolder{Folder: d.Folder, Name: d.Name, Serial: d.Serial, SizeBytes: sizes[d.Folder]}
		_, folder.Attached = attached[d.Serial]
		switch {
		case folder.Attached:
			folder.Target = FolderToSameDrive
			needed[d.Serial] += folder.SizeBytes
		case req.MissingToBuiltIn:
			folder.Target = FolderToBuiltIn
			needed[""] += folder.SizeBytes
		default:
			folder.Target = FolderLeftOut
		}
		if folder.Target != FolderLeftOut {
			summary.RestoreBytes += folder.SizeBytes
		}
		summary.Folders = append(summary.Folders, folder)
	}
	// Chat attachments go back into the data directory, on built-in storage.
	needed[""] += sizes[chatAttachmentsFolder]
	summary.RestoreBytes += sizes[chatAttachmentsFolder]
	if err := checkRestoreSpace(deps.Storage, needed); err != nil {
		return nil, err
	}
	return &preparedDriveRestore{summary: summary, run: run, key: key, dumpDir: dumpDir, cleanup: removeDump}, nil
}

// checkDumpSelfBinding checks the dump's binding with the key derived from
// the authSaltSecret settings value the dump itself holds.
func checkDumpSelfBinding(dumpDir, dbFile, saltSetting string) error {
	var encoded string
	if err := json.Unmarshal([]byte(saltSetting), &encoded); err != nil {
		return errors.New("the backup holds no salt secret to check its binding with")
	}
	secret, err := hex.DecodeString(encoded)
	if err != nil || len(secret) == 0 {
		return errors.New("the backup holds no salt secret to check its binding with")
	}
	key, err := hkdf.Key(sha256.New, secret, nil, bindingKeyInfo, sha256.Size)
	if err != nil {
		return err
	}
	return checkFileBindingWithKey(dumpDir, dbFile, key)
}

// checkRestoreSpace refuses a restore whose files do not fit on a device
// they go to. A device whose free space is not known is not judged.
func checkRestoreSpace(storage *storageutil.StorageService, needed map[string]int64) error {
	if storage == nil {
		return nil
	}
	devices, err := storage.GetManagedDevices()
	if err != nil {
		return fmt.Errorf("read the free space: %w", err)
	}
	for _, d := range devices {
		serial := ""
		if d.UsbInfo != nil {
			serial = d.UsbInfo.GetSerial()
		}
		need, free := needed[serial], int64(d.AvailableBytes)
		if need == 0 || d.TotalBytes == 0 || need <= free {
			continue
		}
		name := d.Name
		if serial == "" {
			name = "this Quark's built-in storage"
		}
		refusal := refuse(http.StatusConflict, RefusalNotEnoughSpace, fmt.Sprintf(
			"This backup needs %s on %s, which has %s free. Plug in the drive those files came from, or leave them on the backup drive for now.",
			humanBytes(need), name, humanBytes(free)))
		refusal.NeededBytes, refusal.FreeBytes = need, free
		return refusal
	}
	return nil
}

// humanBytes is a size in the units a person reads on a drive's box.
func humanBytes(n int64) string {
	const unit = 1000
	if n < unit {
		return fmt.Sprintf("%d bytes", n)
	}
	div, exp := float64(unit), 0
	for v := float64(n) / unit; v >= unit && exp < 3; v /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %s", float64(n)/div, []string{"KB", "MB", "GB", "TB"}[exp])
}

// driveRestoreStateKey is the settings row that says this Quark was restored
// from a backup drive, as a JSON [DriveRestoreState]. The app's banner reads
// it until the copy is done and the person has seen the result.
const driveRestoreStateKey = "driveRestore"

// Post-restore checklist item IDs (#6086).
const (
	ChecklistItemBackups      = "backups"
	ChecklistItemSignIn       = "sign-in"
	ChecklistItemRemoteAccess = "remote-access"
	ChecklistItemBackupKey    = "backup-key"
)

// AllRestoreChecklistItems is every post-restore checklist item in display order.
var AllRestoreChecklistItems = []string{
	ChecklistItemBackups,
	ChecklistItemSignIn,
	ChecklistItemRemoteAccess,
	ChecklistItemBackupKey,
}

// ValidRestoreChecklistItem reports whether item is a known checklist ID.
func ValidRestoreChecklistItem(item string) bool {
	return slices.Contains(AllRestoreChecklistItems, item)
}

// DriveRestoreState is the restore this Quark came back from.
type DriveRestoreState struct {
	BackupSerial string    `json:"backupSerial"`
	DriveName    string    `json:"driveName"`
	Run          string    `json:"run"`
	BackupAt     time.Time `json:"backupAt"`
	StartedAt    time.Time `json:"startedAt"`
	JobID        int64     `json:"jobId"`
	// LeftOut names the drives whose files stayed on the backup drive.
	LeftOut []string `json:"leftOut"`
	// FinishedAt is set once every file is copied, with what the copy did.
	FinishedAt  *time.Time `json:"finishedAt,omitempty"`
	FilesCopied int        `json:"filesCopied"`
	FilesKept   int        `json:"filesKept"`
	// Dismissed is set once an admin has seen the result.
	Dismissed bool `json:"dismissed,omitempty"`
	// ChecklistDone records which post-restore checklist item IDs an admin
	// has ticked off (#6086).
	ChecklistDone []string `json:"checklistDone,omitempty"`
}

// AllChecklistDone reports whether every post-restore checklist item is ticked off.
func (s DriveRestoreState) AllChecklistDone() bool {
	for _, item := range AllRestoreChecklistItems {
		if !slices.Contains(s.ChecklistDone, item) {
			return false
		}
	}
	return true
}

// DriveRestoreJobParams is what the copy job stores. Nothing secret goes
// here: the Backup Key is read from the data directory when the job runs.
type DriveRestoreJobParams struct {
	BackupSerial string          `json:"backupSerial"`
	Run          string          `json:"run"`
	Folders      []RestoreFolder `json:"folders"`
	// TotalBytes is the size of the files to copy, for the progress.
	TotalBytes int64 `json:"totalBytes"`
}

// StartDriveRestoreResult is the restore that was committed.
type StartDriveRestoreResult struct {
	JobID string `json:"jobId"`
	// Summary is what was restored, as [InspectDriveRestore] showed it.
	Summary DriveRestoreSummary `json:"summary"`
}

// StartDriveRestore makes every check [InspectDriveRestore] makes and then
// brings the Quark back: one transaction refuses if an account has appeared,
// replaces the database with the backup's, leaves out the old Quark's
// sessions and its running backup job, pauses every backup drive's schedule,
// records the restore, and queues the job that copies the files. The Backup
// Key is kept in the data directory for that job. The drive is not written
// to, then or by the job.
func StartDriveRestore(ctx context.Context, deps DriveRestoreDeps, req DriveRestoreRequest) (StartDriveRestoreResult, error) {
	prepared, err := prepareDriveRestore(ctx, deps, req)
	if err != nil {
		return StartDriveRestoreResult{}, err
	}
	defer prepared.cleanup()
	summary := prepared.summary

	job := DriveRestoreJobParams{BackupSerial: req.Serial, Run: summary.Run, Folders: []RestoreFolder{}, TotalBytes: summary.RestoreBytes}
	state := DriveRestoreState{
		BackupSerial: req.Serial, DriveName: summary.DriveName, Run: summary.Run, BackupAt: summary.BackupAt,
		StartedAt: time.Now().UTC(), LeftOut: []string{},
	}
	for _, f := range summary.Folders {
		switch f.Target {
		case FolderToSameDrive:
			job.Folders = append(job.Folders, RestoreFolder{Folder: f.Folder, TargetSerial: f.Serial})
		case FolderToBuiltIn:
			job.Folders = append(job.Folders, RestoreFolder{Folder: f.Folder, ToBuiltIn: true})
		default:
			state.LeftOut = append(state.LeftOut, f.Name)
		}
	}
	jobParams, err := json.Marshal(job)
	if err != nil {
		return StartDriveRestoreResult{}, err
	}

	removeKey, err := installBackupKey(deps.dataDir(), prepared.key)
	if err != nil {
		return StartDriveRestoreResult{}, err
	}
	err = db.ApplyDriveRestoreDump(ctx, deps.DBConfig, path.Join(prepared.dumpDir, prepared.run.DBFile),
		func(ctx context.Context, tx *sql.Tx) error {
			queries := db.New(tx)
			if err := pauseSchedulesForRestore(ctx, queries); err != nil {
				return err
			}
			row, err := queries.CreateJob(ctx, db.CreateJobParams{
				Kind: DriveRestoreKind, Name: "Restore from " + summary.DriveName, Params: string(jobParams),
			})
			if err != nil {
				return fmt.Errorf("queue the file restore: %w", err)
			}
			state.JobID = row.ID
			return writeDriveRestoreState(ctx, queries, state)
		})
	if err != nil {
		removeKey()
		if errors.Is(err, db.ErrDriveRestoreAccountsExist) {
			return StartDriveRestoreResult{}, deps.requireUninitialized(ctx)
		}
		return StartDriveRestoreResult{}, fmt.Errorf("restore the database: %w", err)
	}
	return StartDriveRestoreResult{JobID: fmt.Sprint(state.JobID), Summary: summary}, nil
}

// pauseSchedulesForRestore marks the schedule of every backup drive the
// restored database names, so nothing backs up onto, checks or prunes the old
// Quark's drives until an admin sets a schedule again. A drive with no
// schedule gets one that is off and paused.
func pauseSchedulesForRestore(ctx context.Context, queries db.Querier) error {
	backups, err := backupSerials(ctx, queries)
	if err != nil {
		return err
	}
	for serial := range backups {
		plan, err := readSchedule(ctx, queries, serial)
		if err != nil {
			return err
		}
		plan.PausedByRestore = true
		if err := writeSchedule(ctx, queries, serial, plan); err != nil {
			return err
		}
	}
	return nil
}

func writeDriveRestoreState(ctx context.Context, queries db.Querier, state DriveRestoreState) error {
	value, err := json.Marshal(state)
	if err != nil {
		return err
	}
	if err := queries.SetSetting(ctx, db.SetSettingParams{Key: driveRestoreStateKey, Value: string(value)}); err != nil {
		return fmt.Errorf("record the restore: %w", err)
	}
	return nil
}

// ReadDriveRestoreState reads the restore this Quark came back from, nil
// when it never was restored from a backup drive.
func ReadDriveRestoreState(ctx context.Context, queries db.Querier) (*DriveRestoreState, error) {
	value, err := queries.GetSetting(ctx, driveRestoreStateKey)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read the restore: %w", err)
	}
	var state DriveRestoreState
	if err := json.Unmarshal([]byte(value), &state); err != nil {
		return nil, nil
	}
	return &state, nil
}

// DismissDriveRestore marks a finished restore as seen, so the app stops
// reporting it.
func DismissDriveRestore(ctx context.Context, queries db.Querier, state DriveRestoreState) error {
	state.Dismissed = true
	return writeDriveRestoreState(ctx, queries, state)
}

// ReopenDriveRestore brings a dismissed finished restore checklist back while
// items remain undone (#6086).
func ReopenDriveRestore(ctx context.Context, queries db.Querier, state DriveRestoreState) (DriveRestoreState, error) {
	state.Dismissed = false
	if err := writeDriveRestoreState(ctx, queries, state); err != nil {
		return DriveRestoreState{}, err
	}
	return state, nil
}

// SetDriveRestoreChecklistItem marks one post-restore checklist item done or
// undone and persists the updated state (#6086).
func SetDriveRestoreChecklistItem(ctx context.Context, queries db.Querier, state DriveRestoreState, item string, done bool) (DriveRestoreState, error) {
	if !ValidRestoreChecklistItem(item) {
		return DriveRestoreState{}, fmt.Errorf("unknown checklist item %q", item)
	}
	next := make([]string, 0, len(AllRestoreChecklistItems))
	for _, id := range AllRestoreChecklistItems {
		if id == item {
			if done {
				next = append(next, id)
			}
			continue
		}
		if slices.Contains(state.ChecklistDone, id) {
			next = append(next, id)
		}
	}
	state.ChecklistDone = next
	if err := writeDriveRestoreState(ctx, queries, state); err != nil {
		return DriveRestoreState{}, err
	}
	return state, nil
}

// MarkRestoreBackupKeyDone ticks off the Backup Key item on a finished
// restore's checklist when one exists (#6086).
func MarkRestoreBackupKeyDone(ctx context.Context, queries db.Querier) error {
	state, err := ReadDriveRestoreState(ctx, queries)
	if err != nil || state == nil || state.FinishedAt == nil {
		return err
	}
	if slices.Contains(state.ChecklistDone, ChecklistItemBackupKey) {
		return nil
	}
	_, err = SetDriveRestoreChecklistItem(ctx, queries, *state, ChecklistItemBackupKey, true)
	return err
}

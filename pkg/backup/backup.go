// Package backup orchestrates encrypted restic file snapshots and unified
// full-database dumps onto backup drives, verifies repository integrity,
// schedules due backups, and restores files or database subsystems.
package backup

import (
	"context"
	"database/sql"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

type BackupJobStatus string

const (
	BackupStatusPending  BackupJobStatus = "PENDING"
	BackupStatusScanning BackupJobStatus = "SCANNING"
	BackupStatusCopying  BackupJobStatus = "COPYING"
	// BackupStatusPruning is a backup whose snapshot is written, removing the
	// runs the retention policy no longer keeps.
	BackupStatusPruning   BackupJobStatus = "PRUNING"
	BackupStatusCompleted BackupJobStatus = "COMPLETED"
	BackupStatusFailed    BackupJobStatus = "FAILED"
)

// SourceDevice is one managed device a snapshot copies from.
type SourceDevice struct {
	Name   string
	Serial string
	// Files is the device's files namespace.
	Files vfs.VFS
}

type SourceDeviceProgress struct {
	DeviceSerial string `json:"deviceSerial"`
	DeviceName   string `json:"deviceName"`
	FilesTotal   int    `json:"filesTotal"`
	FilesCopied  int    `json:"filesCopied"`
	FilesSkipped int    `json:"filesSkipped"`
	BytesTotal   int64  `json:"bytesTotal"`
	BytesCopied  int64  `json:"bytesCopied"`
}

type BackupJob struct {
	ID                 string                 `json:"id"`
	Status             BackupJobStatus        `json:"status"`
	TargetDeviceSerial string                 `json:"targetDeviceSerial"`
	Progress           float64                `json:"progress"`
	TotalFiles         int                    `json:"totalFiles"`
	FilesCopied        int                    `json:"filesCopied"`
	FilesSkipped       int                    `json:"filesSkipped"`
	TotalBytes         int64                  `json:"totalBytes"`
	BytesCopied        int64                  `json:"bytesCopied"`
	SourceDevices      []SourceDeviceProgress `json:"sourceDevices"`
	ErrorMsg           string                 `json:"errorMsg,omitempty"`
	CreatedAt          time.Time              `json:"createdAt"`
	UpdatedAt          time.Time              `json:"updatedAt"`
	CompletedAt        *time.Time             `json:"completedAt,omitempty"`

	// TargetName is what the app calls the drive backed up onto.
	TargetName string `json:"targetName,omitempty"`
	// SourceNames is what the app calls each drive copied, in the order
	// they are copied. It is set when the backup starts scanning.
	SourceNames []string `json:"sourceNames,omitempty"`
	// CurrentSource is the name of the drive being copied now. Empty before
	// copying starts and after the backup completes.
	CurrentSource string `json:"currentSource,omitempty"`
}

type BackupProgressData = eventbus.BackupProgressData

// ManifestDrive describes one source drive included in a snapshot run.
type ManifestDrive struct {
	// Folder is the drive's display label in the run: "Built-in storage", or
	// the drive's name and the first 8 characters of its serial, as
	// "Photos (USB 90C82C65)".
	Folder string `json:"folder"`
	// Serial is the source drive's serial, "" for built-in storage.
	Serial string `json:"serial"`
	// Name is the source drive's name when the run was taken.
	Name string `json:"name"`
	// HostPath is the absolute host path backed up into restic, used internally
	// for targeted restores. Omitted from JSON responses when empty.
	HostPath string `json:"-"`
}

// Run is one complete snapshot stored in the backup drive's restic repository.
type Run struct {
	// Folder is the run's human-readable identifier ("2026-11-07 21.57", or
	// the restic short snapshot ID when no custom run label was tagged).
	Folder string `json:"folder"`
	// CompletedAt is when the run completed.
	CompletedAt time.Time `json:"completedAt"`
	// Drives lists each source drive captured in the run.
	Drives []ManifestDrive `json:"drives"`
	// SizeBytes is the total logical size of files captured in the run.
	SizeBytes int64 `json:"sizeBytes"`
	// FutureDated is set by [ListDriveRuns] on a run stamped after now: the
	// clock was ahead when it was taken, or is behind now. While one is on the
	// drive, no backup removes old runs from it.
	FutureDated bool `json:"futureDated,omitempty"`
	// SnapshotID is the underlying restic snapshot ID, not part of the wire API.
	SnapshotID string `json:"-"`
	// DBFile is the canonical database dump filename stored in the snapshot.
	DBFile string `json:"-"`
	// DBHostDir is the host staging directory path archived by restic for the DB dump.
	DBHostDir string `json:"-"`
	// serials is every drive serial the snapshot recorded, including a drive
	// Drives leaves out; nil when the run was not read from a snapshot.
	serials []string
	// undecoded marks a snapshot whose metadata did not decode, so the drives
	// it holds are unknown. Retention never expires it.
	undecoded bool
}

// RunCopy is one data drive a backup drive holds a copy of: the newest
// complete run on that drive naming the data drive.
type RunCopy struct {
	// Serial is the data drive's serial, "" for built-in storage.
	Serial string `json:"serial"`
	// Name is the data drive's name when that run was taken.
	Name string `json:"name"`
	// CompletedAt is when that run completed.
	CompletedAt time.Time `json:"completedAt"`
}

type VerifyResult struct {
	// Run is the run that was verified.
	Run       string   `json:"run"`
	OK        int      `json:"ok"`
	Missing   []string `json:"missing,omitempty"`
	Corrupted []string `json:"corrupted,omitempty"`
	Added     []string `json:"added,omitempty"`
	Errors    []string `json:"errors,omitempty"`
}

// VaultImportResult reports what [ImportVault] / [RestoreVault] restored.
type VaultImportResult struct {
	// Accounts is how many accounts got their vault key back.
	Accounts int `json:"accounts"`
	Items    int `json:"items"`
	// UnmatchedUsers is the usernames in the backup with no account on this
	// Quark, sorted.
	UnmatchedUsers []string `json:"unmatchedUsers"`
	// BackupPasswordAccounts is the restored accounts, sorted, whose vault
	// was wrapped over a salt other than the account's own on this Quark.
	BackupPasswordAccounts []string `json:"backupPasswordAccounts"`
	// RestoredAccounts is the usernames, sorted, of every account here that
	// got a vault back.
	RestoredAccounts []string `json:"restoredAccounts"`
	// RestoredUserIDs is RestoredAccounts' user ids, in the same order, for
	// the caller to publish vault_changed to. Not part of the answer.
	RestoredUserIDs []int64 `json:"-"`
	// Run is the run [RestoreVault] read the vault from.
	Run string `json:"run,omitempty"`
}

// RestoreVaultParams asks for the vault data from a snapshot on a drive.
type RestoreVaultParams struct {
	Ctx context.Context
	// LiveDB is the live database the backup is restored into.
	LiveDB *sql.DB
	// Queries reads the drive's role, which must be snapshot-backup.
	Queries db.Querier
	// Registry holds the backup drive's files namespace.
	Registry     vfs.Registry
	DeviceSerial string
	// Run is the run to restore from. Empty is the newest complete run.
	Run string
}

// RestoreChatParams asks for the chat data from a snapshot on a drive.
type RestoreChatParams = RestoreVaultParams

// RestorePostgresParams asks for the PostgreSQL dump from a snapshot on a drive.
type RestorePostgresParams = RestoreVaultParams

// PostgresImportResult reports what [RestorePostgres] restored.
type PostgresImportResult struct {
	// Run is the run [RestorePostgres] read the dump from.
	Run string `json:"run,omitempty"`
}

// ChatImportResult reports what [ImportChat] / [RestoreChat] restored.
type ChatImportResult struct {
	Channels int `json:"channels"`
	Messages int `json:"messages"`
	// UnmatchedUsers is the usernames in the backup with no account on this
	// Quark, sorted.
	UnmatchedUsers []string `json:"unmatchedUsers"`
	// Run is the run [RestoreChat] read the chat from.
	Run string `json:"run,omitempty"`
}

// RestoreLibraryParams asks for the library data from a snapshot on a drive.
type RestoreLibraryParams struct {
	RestoreVaultParams
	// Storage names the attached drives, which is how a drive that changed
	// serial since the run is known again. Nil follows no drive.
	Storage *storageutil.StorageService
}

// LibraryImportResult reports what [ImportLibrary] / [RestoreLibrary] restored.
type LibraryImportResult struct {
	// Albums is the albums accounts made themselves. The system Favorites
	// albums come back too, and are not counted.
	Albums int `json:"albums"`
	// AlbumItems is the photos in albums, the Favorites albums included.
	AlbumItems int `json:"albumItems"`
	Favorites  int `json:"favorites"`
	// Settings is the accounts whose settings came back.
	Settings int `json:"settings"`
	// UnattachedDriveItems is the favorites, album items, and archive/private
	// marks that name a drive which is not attached.
	UnattachedDriveItems int `json:"unattachedDriveItems"`
	// UnmatchedUsers is the usernames in the backup with no account on this
	// Quark, sorted.
	UnmatchedUsers []string `json:"unmatchedUsers"`
	// Run is the run [RestoreLibrary] read the library from.
	Run string `json:"run,omitempty"`
}

type SnapshotBackupParams struct {
	TargetDeviceSerial string
	Job                *BackupJob
	// Save is called with Job each time its status or progress changes. Nil
	// saves nothing.
	Save     func(job *BackupJob)
	EventBus *eventbus.Bus
	// LiveDB is the live PostgreSQL database dumped beside the files as a
	// custom-format pg_dump. Nil skips DB dump.
	LiveDB      *sql.DB
	IOSemaphore *iosemutil.Semaphore // throttles IO to yield to interactive requests
	// Queries holds the target's run cache and binding secret. Nil skips both.
	Queries db.Querier
	// Runner overrides the default ResticRunner when non-nil.
	Runner ResticRunner
}

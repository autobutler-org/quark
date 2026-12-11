package v0_storage

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// router holds the read-only routes that describe the Quark's storage.
type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/storage/devices/status", r.listDeviceStatuses),
		serverutil.ApiRoute("GET", "/storage/protection", r.getProtectionStatus),
		serverutil.ApiRoute("GET", "/storage/devices/snapshot-backup/status/:jobId", r.getSnapshotBackupStatus),
	}, routeOps)
}

// adminRouter holds the routes that mount, re-role, rename or back up drives.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("DELETE", "/storage/devices/usb/:serial", r.disableUsbStorageDevice),
		serverutil.ApiRoute("POST", "/storage/devices/usb/:serial", r.enableUsbStorageDevice),
		serverutil.ApiRoute("PATCH", "/storage/devices/rename", r.renameDevice),
		serverutil.ApiRoute("PUT", "/storage/devices/role", r.setDeviceRole, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup", r.startSnapshotBackup),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup/verify", r.verifySnapshotBackup),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup/restore-vault", r.restoreSnapshotVault, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup/restore-chat", r.restoreSnapshotChat, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup/restore-library", r.restoreSnapshotLibrary, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/devices/snapshot-backup/restore-files", r.restoreSnapshotFiles),
		serverutil.ApiRoute("GET", "/storage/devices/snapshot-backup/runs", r.listBackupRuns),
		serverutil.ApiRoute("DELETE", "/storage/devices/snapshot-backup/runs", r.deleteBackupRun),
		serverutil.ApiRoute("GET", "/storage/devices/snapshot-backup/schedule", r.getBackupSchedule),
		serverutil.ApiRoute("PUT", "/storage/devices/snapshot-backup/schedule", r.setBackupSchedule),
	}, routeOps)
}

// setBackupScheduleBody is what setting a backup drive's schedule reads.
type setBackupScheduleBody struct {
	// "" is built-in storage, so the field is not binding:"required".
	DeviceSerial string `json:"deviceSerial"`
	// Cadence is off, daily, weekly or monthly.
	Cadence string `json:"cadence"`
	// SourceSerials are the data drives to copy; empty is every data drive.
	SourceSerials []string `json:"sourceSerials"`
}

// deleteBackupRunBody is what deleting a backup run reads.
type deleteBackupRunBody struct {
	// "" is built-in storage, so the field is not binding:"required".
	DeviceSerial string `json:"deviceSerial"`
	// Run is the run's folder under backups/ on the drive. Any name that
	// is not a listed run, empty included, is 404.
	Run string `json:"run"`
}

// restoreSnapshotFilesBody is what the file restore reads.
type restoreSnapshotFilesBody struct {
	// "" is built-in storage, so the field is not binding:"required".
	DeviceSerial string `json:"deviceSerial"`
	// MissingToBuiltIn puts the files of a device that is no longer attached
	// on built-in storage.
	MissingToBuiltIn bool `json:"missingToBuiltIn"`
	// Run is the run to restore, a folder under backups/ on the drive. Empty
	// is the newest complete run.
	Run string `json:"run"`
}

// verifySnapshotBackupBody is what the verify reads.
type verifySnapshotBackupBody struct {
	// "" is built-in storage, so the field is not binding:"required".
	DeviceSerial string `json:"deviceSerial"`
	// Full hashes every file; otherwise only sizes are compared.
	Full bool `json:"full"`
	// Run is the run to verify, a folder under backups/ on the drive. Empty
	// is the newest complete run.
	Run string `json:"run"`
}

// restoreSnapshotBody is what the vault, chat and library restores read.
type restoreSnapshotBody struct {
	// "" is built-in storage, so the field is not binding:"required".
	DeviceSerial string `json:"deviceSerial"`
	// Password is the standard base64 auth key of the admin's login
	// password, as DELETE /vault takes it.
	Password string `json:"password"`
	// Run is the run to restore from, a folder under backups/ on the drive.
	// Empty is the newest complete run.
	Run string `json:"run"`
}

// maxRestoreRequestBytes bounds a restore's body, a serial, a run and an auth
// key.
const maxRestoreRequestBytes = 1 << 10

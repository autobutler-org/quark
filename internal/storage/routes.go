package storage

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"net/http"
	"time"
)

// Deps holds the dependencies for the /api/v1/storage routers.
type Deps struct {
	Database      *db.DatabaseSqlc
	EventBus      *eventbus.Bus
	JobQueue      *jobutil.Queue
	Storage       *storageutil.StorageService
	VFSRegistry   vfs.Registry
	MultiInstance bool
	// SharedHost is a Quark that is one service among others on a machine it
	// does not manage (#5458): it mounts and ejects no drives.
	SharedHost bool
	// Offsite reaches the off-site backup's bucket; nil is restic's own S3
	// backend ([backup.OpenOffsiteRepository]). Tests set a fake.
	Offsite backup.OffsiteOpener
	// Now is the clock the off-site copy's schedule is judged from; nil is
	// time.Now. Tests set a fixed one.
	Now func() time.Time
	// DBConfig is how to reach Database; a restore from a backup drive
	// stages the backup's dump beside it.
	DBConfig db.Config
	// DataDir overrides the Quark's data directory, where the Backup Key is.
	DataDir string
}

// dataDir is the Quark's data directory.
func (r *router) dataDir() string {
	if r.deps.DataDir != "" {
		return r.deps.DataDir
	}
	return storageutil.GetDataDir()
}

// dataDir is the Quark's data directory.
func (r *adminRouter) dataDir() string {
	if r.deps.DataDir != "" {
		return r.deps.DataDir
	}
	return storageutil.GetDataDir()
}

// NewRouter returns the read-only router for /api/v1/storage.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the routes that change the Quark's drives. Mount it
// behind middleware.RequireAdmin: they affect every account on the Quark.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"PATCH /storage/devices/rename": {
		Summary:     "Rename a storage device",
		Description: "Sets a custom display name for a storage device identified by its serial number",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Required: true, Description: "Device serial (empty string for internal device)"},
		},
		Request:         map[string]any{},
		RequestRequired: true,
		RequestDesc:     "{name: string}",
		Response:        map[string]any{},
		Errors:          []int{400, 500},
	},
	"PUT /storage/devices/role": {
		Summary:         "Set the role of a storage device",
		Description:     "Assigns a role (default-storage, snapshot-backup, unassigned) to a device. Requires the caller's login password again. A drive whose health.verdict is replace-soon is refused with 409 unless acknowledgeHealth is true. Watch does not block. Unknown is not healthy. Files already on the drive are left in place. Switching default storage to a drive in worse health than the current one uses the stronger 409 text.",
		Tags:            []string{"storage"},
		Request:         map[string]any{},
		RequestRequired: true,
		RequestDesc:     "{serial: string, role: string, username: string, password: string, acknowledgeHealth: bool}",
		Response:        map[string]any{},
		Errors:          []int{400, 401, 409, 426, 500},
	},
	"POST /storage/devices/snapshot-backup": {
		Summary:         "Start a snapshot backup to a device",
		Description:     "Queues a job that backs up the data drives and a canonical full PostgreSQL database dump (pg_dump) into an encrypted restic repository under backups/restic on the target snapshot-backup device. sourceSerials names the data drives to copy; empty or absent is every data drive, every managed device but the target and the other snapshot-backup drives. Built-in storage is the serial \"\", as it is for targetDeviceSerial. Each named serial must be an attached data drive; the target, another snapshot-backup drive, or a drive that is not attached is a 400. Answers 409 while the target already has a pending or running backup, whichever instance started it, and 409 when the target's health.verdict is replace-soon unless acknowledgeHealth is true. Watch does not block. It asks for no password. No source's own backups/ folder is archived. jobId is what the status route takes.",
		Tags:            []string{"storage"},
		Request:         map[string]any{},
		RequestRequired: true,
		RequestDesc:     "{targetDeviceSerial: string, sourceSerials: []string, acknowledgeHealth: bool}",
		ResponseStatus:  202,
		Response:        map[string]any{},
		Errors:          []int{400, 409, 500},
	},
	"POST /storage/devices/snapshot-backup/restore-chat": {
		Summary:         "Restore the chat from a snapshot backup",
		Description:     "Re-confirms the caller with password, which carries the auth key of the admin's login password, exactly as POST /storage/devices/snapshot-backup/restore-vault takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is restored. Shares the sign-in rate limit, and the body is at most 1 KiB. Then restores the chat backup a snapshot wrote into one run on the drive, which must have the snapshot-backup role: run, a folder under backups/, or the newest complete run when it is empty. The answer names the run. The restore replaces an empty chat: one with no message and no channel but general. A chat that already has messages or channels is refused, and a refused or failed restore changes nothing. The restore goes back onto the accounts the backup was taken from: each account in it is the account here with the same id and the same username. An account made again with the same id and username cannot be told apart from the old one and is taken as it. When an account here has the id of a different account in the backup, or the username of one with another id, or is still waiting for approval, the restore is a 409 naming the backup's usernames, and nothing changes; a disabled account still matches. unmatchedUsers names the backup's accounts that are no longer here; their messages, channels and events stay with no author, and their memberships, reactions, poll answers, attachments and chat keys are not restored. An account's chat key is replaced by the one the backup has for it. A channel shared with a group goes back onto the group here with the same id and the same name: when such a group's id or name belongs to a different group here, the restore is a 409 naming the backup's groups, and nothing changes; a membership of a group that is no longer here is not restored. Also refused, changing nothing, when this Quark did not write the backup: its MAC is another Quark's, the file changed after the snapshot, or it has no MAC. Every snapshot this Quark writes has one. Every channel's members are sent chat_channel_changed. Every attempt past the password check is written to the server log.",
		Tags:            []string{"storage"},
		Request:         restoreSnapshotBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive, the run, and the admin's auth key",
		Response:        backup.ChatImportResult{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 426, 429, 500},
	},
	"POST /storage/devices/snapshot-backup/restore-files": {
		Summary:         "Restore files from a snapshot backup",
		Description:     "Queues a snapshot-restore job that copies each device's folder in one run on the drive, which must have the snapshot-backup role, back onto the device the run's manifest says it was copied from. run names the run, a folder under backups/; empty is the newest complete one. A run still being written is never restored. The answer names the run. A file already at the target path is kept as it is: a restore never overwrites. Each copy lands under its name only once it is whole, so a failed restore leaves every file already copied and the rest of the target in place. A snapshot never removes a file that left its source, so a restore brings back files deleted since. The folder of a device that is no longer attached goes into a folder of the same name on built-in storage when missingToBuiltIn is true, and is named in missing otherwise.",
		Tags:            []string{"storage"},
		Request:         restoreSnapshotFilesBody{},
		RequestRequired: true,
		RequestDesc:     "The snapshot drive, the run, and whether a gone device's files go to built-in storage",
		ResponseStatus:  202,
		Response:        backup.StartRestoreFilesResult{},
		Errors:          []int{400, 401, 404, 409, 500},
	},
	"POST /storage/devices/snapshot-backup/restore-library": {
		Summary:         "Restore albums, favorites and account settings from a snapshot backup",
		Description:     "Re-confirms the caller with password, which carries the auth key of the admin's login password, exactly as POST /storage/devices/snapshot-backup/restore-chat takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is restored. Shares the sign-in rate limit, and the body is at most 1 KiB. Then restores the library backup a snapshot wrote into one run on the drive, which must have the snapshot-backup role: run, a folder under backups/, or the newest complete run when it is empty. The answer names the run. The restore replaces an empty library: one where no account has an album of its own or a favorite. The empty Favorites album each account starts with does not count. A Quark that already has albums or favorites is refused, and a refused or failed restore changes nothing. The restore goes back onto the accounts the backup was taken from: each account in it is the account here with the same id and the same username. An account made again with the same id and username cannot be told apart from the old one and is taken as it. When an account here has the id of a different account in the backup, or the username of one with another id, or is still waiting for approval, the restore is a 409 naming the backup's usernames, and nothing changes; a disabled account still matches. unmatchedUsers names the backup's accounts that are no longer here, whose albums, favorites, marks, tags, settings and photo backup devices are not restored. An account's settings, and a photo import it has both here and in the backup, are replaced by the backup's. A photo backup device it has both here and in the backup keeps the one here and its uploads, which are newer. A favorite, album item or archived or private mark keeps the drive serial it was backed up with, and unattachedDriveItems counts the ones whose drive is not attached now. Also refused, changing nothing, when this Quark did not write the backup: its MAC is another Quark's, the file changed after the snapshot, or it has no MAC. Every snapshot this Quark writes has one. Every attempt past the password check is written to the server log.",
		Tags:            []string{"storage"},
		Request:         restoreSnapshotBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive, the run, and the admin's auth key",
		Response:        backup.LibraryImportResult{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 426, 429, 500},
	},
	"POST /storage/devices/snapshot-backup/restore-vault": {
		Summary:         "Restore every account's vault from a snapshot backup",
		Description:     "Re-confirms the caller with password, which carries the auth key of the admin's login password, exactly as DELETE /vault takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is restored. Shares the sign-in rate limit, and the body is at most 1 KiB. Then restores the vault backup a snapshot wrote into one run on the drive, which must have the snapshot-backup role: run, a folder under backups/, or the newest complete run when it is empty. The answer names the run. Each vault comes back under the account of the same username, letter for letter. Refused while any vault has items, when an account the backup has a vault for already has a vault key here (a restore never replaces one), when a backed-up vault has no account of its username here, and when a backed-up key or item would be refused as an API write. Every refusal names the accounts and changes nothing. Also refused, changing nothing, when this Quark did not write the backup: its MAC is another Quark's, the file changed after the snapshot, or it has no MAC. Every snapshot this Quark writes has one. restoredAccounts names every account that got a vault back, and each is sent vault_changed. backupPasswordAccounts names the accounts whose vault opens with the password they had when the backup was taken, as every vault restored onto new hardware does. Every attempt past the password check is written to the server log.",
		Tags:            []string{"storage"},
		Request:         restoreSnapshotBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive, the run, and the admin's auth key",
		Response:        backup.VaultImportResult{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 426, 429, 500},
	},
	"DELETE /storage/devices/snapshot-backup/runs": {
		Summary:         "Delete a backup from a backup drive",
		Description:     "Permanently removes one snapshot run from the drive's restic repository with restic forget --prune, as GET /storage/devices/snapshot-backup/runs names it. Only a listed run is deleted: any other name is 404. While a backup onto the drive is pending or running, a restore is waiting to read the run, or a check, verify, delete or restore is using the drive, it is 409. The drive's protection status reads without the run afterwards, and backup_deleted is published with the drive's serial and the run.",
		Tags:            []string{"storage"},
		Request:         deleteBackupRunBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive and the run",
		Response:        backup.DeleteRunResult{},
		Errors:          []int{400, 401, 404, 409, 500},
	},
	"GET /storage/devices/snapshot-backup/runs": {
		Summary:     "List the backups on a backup drive",
		Description: "Lists the completed restic snapshot runs on a drive with the snapshot-backup role, newest first: each run's label, completion time, logical size, and captured drives. futureDated is true on a run stamped more than 5 minutes after the Quark's clock: while the drive holds one, a finished backup removes no old backups from it. A drive with no backups lists none.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "deviceSerial", In: "query", Description: "The backup drive's serial; empty or absent is built-in storage"},
		},
		Response: backup.ListDriveRunsResult{},
		Errors:   []int{400, 401, 404, 500},
	},
	"GET /storage/devices/snapshot-backup/schedule": {
		Summary:     "Read a backup drive's schedule",
		Description: "Reads how often the Quark backs up onto a drive with the snapshot-backup role. cadence is off, daily, weekly or monthly, off when none was set. sourceSerials are the data drives the schedule copies, built-in storage as \"\"; empty is every data drive. due is true when the cadence is not off and the newest run on the drive holding a scheduled source (any run, when every data drive is scheduled) completed longer ago than the cadence (24 hours, 7 days, 30 days), or there is none. The runs are read from the drive when it is attached and from its last scan when it is away. waitingForDrive is true when the backup is due and the drive is not attached: it starts once the drive is plugged in.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "deviceSerial", In: "query", Description: "The backup drive's serial; empty or absent is built-in storage"},
		},
		Response: backup.GetScheduleResult{},
		Errors:   []int{400, 401, 500},
	},
	"PUT /storage/devices/snapshot-backup/schedule": {
		Summary:         "Set a backup drive's schedule",
		Description:     "Sets how often the Quark backs up onto a drive with the snapshot-backup role, which need not be attached. cadence is off, daily, weekly or monthly; anything else is a 400. sourceSerials names the data drives to copy, built-in storage as \"\"; empty or absent is every data drive. A source that is the drive itself or another snapshot-backup drive is a 400. A source that is not attached is kept, and left out of a backup while it is away. Every 15 minutes, and whenever a drive is plugged in or removed, the Quark starts a backup onto each attached drive whose schedule is due, as GET /storage/devices/snapshot-backup/schedule reports it. It skips a drive with a backup already pending or running, and a drive whose health.verdict is replace-soon, which still needs a backup started by hand with acknowledgeHealth. When the schedule set here is due and the drive is attached, the backup starts at once and jobId names it. Publishes backup_schedule_changed with the drive's serial.",
		Tags:            []string{"storage"},
		Request:         setBackupScheduleBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive and its schedule",
		Response:        backup.SetScheduleResult{},
		Errors:          []int{400, 401, 500},
	},
	"GET /storage/devices/snapshot-backup/status/{jobId}": {
		Summary:     "Get snapshot backup job status",
		Description: "Returns the current status of a snapshot backup job, read from its row in the jobs table, so any instance answers and a backup cut off by a restart reads as FAILED. 404 means the id is not a backup job's.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "jobId", In: "path", Required: true, Description: "Job ID"},
		},
		Response: backup.BackupJob{},
		Errors:   []int{404},
	},
	"POST /storage/devices/snapshot-backup/verify": {
		Summary:         "Verify integrity of a snapshot backup",
		Description:     "Runs restic check on the backup drive's repository (with --read-data when full is true) for one run; empty is the newest complete run. The answer names the run it checked. It is 409 while a backup, check, delete or restore is using the drive.",
		Tags:            []string{"storage"},
		Request:         verifySnapshotBackupBody{},
		RequestRequired: true,
		RequestDesc:     "The backup drive, the run, and whether to hash every file",
		Response:        backup.VerifyResult{},
		Errors:          []int{400, 404, 409, 500},
	},
	"GET /storage/devices/status": {
		Summary:     "List storage device statuses",
		Description: "Returns statuses for all known storage devices, along with hardware, whose available says whether this Quark manages drives (mounting, ejecting and giving them a role) and whose reason says why not: multi_instance, where only the shared files root is exposed, or shared_host, where the Quark is one service among others on a machine it does not manage. multiInstance repeats the first reason for older apps. Each device's health object is verdict (healthy, watch, replace-soon, or unknown), reason (one sentence), and when a read succeeded smartStatus, reallocatedSectors, pendingSectors, powerOnHours, temperatureCelsius, media (spinning or solid-state), and linkSpeed. worseThanDefault is true when the verdict is worse than the current default-storage drive (healthy, then watch, then unknown, then replace-soon). health is omitted until a read is attempted. Unknown is never reported as healthy, including when the health tool is not installed. Age is power-on hours; a heavily used drive does not claim a manufacture year. cameraCard is true for a mounted USB drive with a DCIM folder at the top of its volume, which GET /storage/devices/camera-card describes.",
		Tags:        []string{"storage"},
		Response:    map[string]any{},
		Errors:      []int{500},
	},
	"DELETE /storage/devices/usb/{serial}": {
		Summary:     "Disable (unmount) a USB storage device",
		Description: "Unmounts a USB storage device identified by serial. Refused with 409 when GET /storage/devices/status reports hardware as unavailable.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "path", Required: true, Description: "Device serial"},
		},
		Response: map[string]any{},
		Errors:   []int{400, 404, 409, 500},
	},
	"POST /storage/devices/usb/{serial}": {
		Summary:     "Enable (mount) a USB storage device",
		Description: "Mounts a USB storage device identified by serial and returns mount info. Refused with 409 when GET /storage/devices/status reports hardware as unavailable.",
		Tags:        []string{"storage"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "path", Required: true, Description: "Device serial"},
		},
		Response: map[string]any{},
		Errors:   []int{400, 404, 409, 500},
	},
	"GET /storage/offsite": {
		Summary:     "Read the off-site backup",
		Description: "Reports the Quark's off-site copy: an encrypted restic repository in an S3-compatible bucket the household chose and pays its provider for directly. configured is false, and state not-set-up, until an admin sets one up. state is waiting (set up, first copy not started), copying (a copy is pending or running, and jobId names its job for GET /storage/devices/snapshot-backup/status/{jobId}), paused (the overnight window closed on a copy before it was whole; it continues in the next window), current, behind (the newest whole copy is older than 14 days, or 35 on the weekly schedule), retrying (the last copy failed once and the Quark will try again), or failed (two copies failed in a row, or one failed in a way trying again cannot fix). failure says why, while state is retrying or failed: sign-in (the provider refused the access keys), bucket (no such bucket, or the keys may not use it), full, unreachable, key (the bucket holds another Quark's backup) or other. lastCopyAt is when the newest whole copy finished, null before any. nextCopyAt is when the schedule next starts one. needsAccessKeys is true when the stored access keys cannot be opened on this Quark, as after a restore onto new hardware. The answer never carries the access keys or the Backup Recovery Key. Refetch on backup_started, backup_completed, backup_failed, and on backup_schedule_changed whose deviceSerial is offsite-cloud.",
		Tags:        []string{"storage"},
		Response:    backup.OffsiteStatus{},
		Errors:      []int{500},
	},
	"PUT /storage/offsite": {
		Summary:         "Set up or change the off-site backup",
		Description:     "Re-confirms the caller with password, which carries the auth key of the admin's login password, exactly as POST /storage/devices/snapshot-backup/restore-vault takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is changed. Shares the sign-in rate limit, and the body is at most 4 KiB. provider is backblaze-b2, cloudflare-r2 or s3. endpoint is the provider's S3 address; a bare host gets https://, and anything but https, or with a path, is a 400. accessKeyId and secretAccessKey sign in to the bucket and should be a key restricted to that one bucket; both empty keeps the stored pair when endpoint and bucket are unchanged. schedule is overnight (every night between 01:00 and 06:00 in timeZone, stopping when the window closes and continuing the next night), daily (once every 24 hours) or weekly (one night a week). speed is gentle (4 Mbps), faster (25 Mbps) or unlimited; empty is faster overnight and weekly, gentle daily. timeZone is the admin's IANA zone. recoveryKey is the household's Backup Recovery Key: 16 words of the recovery phrase word list, made on the admin's device. It is required the first time a bucket is set up, is added to the repository as a second key beside this Quark's own, and is never stored on the Quark; when sent again for the same bucket it is added as another key. The Quark opens the bucket before saving anything, making the encrypted repository when the bucket is empty. A provider that refuses the keys, a missing bucket, an unreachable provider, a full bucket, or a bucket holding another Quark's backup is a 422 whose error is a sentence for the person, and nothing is saved. Everything is encrypted on the Quark before it is uploaded: the provider holds ciphertext only. The access keys are stored sealed under a machine key that is in no backup, and are never returned or logged. Publishes backup_schedule_changed with deviceSerial offsite-cloud, and starts a copy at once when one is due. Every attempt past the password check is written to the server log, without the keys.",
		Tags:            []string{"storage"},
		Request:         setOffsiteBody{},
		RequestRequired: true,
		RequestDesc:     "The bucket, its access keys, the schedule, the Backup Recovery Key, and the admin's auth key",
		Response:        backup.OffsiteStatus{},
		Errors:          []int{400, 401, 403, 413, 422, 426, 429, 500},
	},
	"DELETE /storage/offsite": {
		Summary:         "Turn the off-site backup off",
		Description:     "Re-confirms the caller with password, exactly as PUT /storage/offsite takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is changed. Shares the sign-in rate limit, and the body is at most 4 KiB. Forgets the bucket, its sealed access keys and the copy's history, so no copy runs again. What is already in the bucket stays there, encrypted, for the household to keep or delete at their provider. 404 when no off-site backup is set up, and 409 while a copy is pending or running. Publishes backup_schedule_changed with deviceSerial offsite-cloud. Every attempt past the password check is written to the server log.",
		Tags:            []string{"storage"},
		Request:         removeOffsiteBody{},
		RequestRequired: true,
		RequestDesc:     "The admin's auth key",
		Response:        backup.OffsiteStatus{},
		Errors:          []int{400, 401, 403, 404, 409, 413, 426, 429, 500},
	},
	"POST /storage/offsite/backup": {
		Summary:     "Start an off-site copy now",
		Description: "Queues a copy to the off-site bucket whatever its schedule says, as a snapshot-backup job named Off-site backup: the same snapshot a backup drive gets, every data drive's files and a full database dump, encrypted by restic before upload and streamed without being staged whole. jobId is what GET /storage/devices/snapshot-backup/status/{jobId} takes. 404 when no off-site backup is set up, and 409 while a copy is already pending or running. A copy started inside the overnight window of an overnight or weekly schedule still stops when the window closes.",
		Tags:        []string{"storage"},
		Response:    startOffsiteBackupResult{},
		Errors:      []int{404, 409, 500},
	},
	"GET /storage/protection": {
		Summary:     "Get data protection status",
		Description: "Reports how protected the files are, per drive. A data drive is every connected drive that is not a snapshot-backup drive: built-in storage, the default-storage drive, and unassigned drives. A backup drive is every snapshot-backup drive, connected or not. A backup drive's copy of a data drive is its newest restic snapshot that holds that data drive, dated when the backup completed. An attached backup drive's snapshots are read on every request, and a backup drive that is away answers from the scan cached when it was last attached; one never scanned has no copies. A copy counts when the backup drive's health verdict is not replace-soon, the Quark's last check of the backup drive did not fail after the copy was made, the copy is inside 30 days, and the backup drive is on a different physical disk from the data drive; two partitions of one backup disk count once per data drive. A data drive with no counting copy is unprotected, one is basic, and two or more is protected. level is the weakest data drive's. sentence is one plain sentence. nextStep is start-backup when a backup drive could give the weakest data drive another counting copy, assign-backup-role when none can, and keep-one-elsewhere when every data drive is protected. dataDrives lists each data drive's copies with whether each counts and why not. backupDrives lists each backup drive's state (retired, receiving, away, no-copies, current, or behind, first match wins), the data drives it holds, and lastCheck, the Quark's last check of it (checkedAt and passed), null when never checked. The Quark checks the newest run of each attached backup drive on its own, as POST /storage/devices/snapshot-backup/verify does without full, after a backup onto it completes and at most once a week otherwise; a drive that is away keeps its last result. copies is how many copies of the weakest data drive count, and lastCheckedAt the oldest last check of the drives holding them, null when there are none or one was never checked. backupKeyConfirmed is whether an admin has confirmed writing down the current Backup Key, and backupKeyNeedsConfirmation is true while at least one backup drive holds a complete run and the key has not been confirmed (#6086). Every account may read this. Refetch when a backup completes or fails (backup_completed, backup_failed), when a check finishes (backup_checked, which reaches every account), and when the Backup Key is confirmed (backup_key_confirmed).",
		Tags:        []string{"storage"},
		Response:    ProtectionStatus{},
		Errors:      []int{500},
	},
}

// router holds the read-only routes that describe the Quark's storage.
type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return append(serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/storage/devices/status", r.listDeviceStatuses),
		serverutil.ApiRoute("GET", "/storage/protection", r.getProtectionStatus),
		serverutil.ApiRoute("GET", "/storage/devices/snapshot-backup/status/:jobId", r.getSnapshotBackupStatus),
	}, routeOps), serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/storage/drive-restore", r.getDriveRestore),
	}, driveRestoreOps)...)
}

// adminRouter holds the routes that mount, re-role, rename or back up drives.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return append(serverutil.AttachOperations([]*serverutil.Route{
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
		serverutil.ApiRoute("GET", "/storage/offsite", r.getOffsite),
		serverutil.ApiRoute("PUT", "/storage/offsite", r.setOffsite, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("DELETE", "/storage/offsite", r.removeOffsite, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/offsite/backup", r.startOffsiteBackup),
	}, routeOps), serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/storage/drive-restore/dismiss", r.dismissDriveRestore),
		serverutil.ApiRoute("POST", "/storage/drive-restore/reopen", r.reopenDriveRestore),
		serverutil.ApiRoute("PUT", "/storage/drive-restore/checklist", r.setDriveRestoreChecklistItem),
		serverutil.ApiRoute("POST", "/storage/backup-key", r.showBackupKey, serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/storage/backup-key/confirm", r.confirmBackupKey),
	}, driveRestoreOps)...)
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

// builtInStorageName is what the app calls the internal drive, whatever its
// volume is named.
const builtInStorageName = "Built-in storage"

// ProtectionLevel returns the weakest data-protection level across this
// Quark's data drives ("protected", "basic", or "unprotected") for the
// Settings hub summary (#5170). Returns an empty string when storage or the
// database is unavailable.
func ProtectionLevel(ctx context.Context, deps Deps) (string, error) {
	if deps.Database == nil || deps.Storage == nil {
		return "", nil
	}
	result, err := (&router{deps: deps}).protectionStatus(ctx)
	if err != nil {
		return "", err
	}
	return string(result.Level), nil
}

// protectionStatus loads the roles, the connected devices, the copies each
// backup drive's snapshots hold (from its last scan when it is away), and
// the backup drives a snapshot is pending or running onto, and derives the
// protection status.
func (r *router) protectionStatus(ctx context.Context) (StatusResult, error) {
	queries := r.deps.Database.Queries
	roles, err := queries.GetAllDeviceRoles(ctx)
	if err != nil {
		return StatusResult{}, fmt.Errorf("list device roles: %w", err)
	}
	names, err := queries.GetAllDeviceNames(ctx)
	if err != nil {
		return StatusResult{}, fmt.Errorf("list device names: %w", err)
	}
	roots, err := r.deps.Storage.GetManagedRoots()
	if err != nil {
		return StatusResult{}, fmt.Errorf("list storage devices: %w", err)
	}

	displayNames := make(map[string]string, len(names))
	for _, name := range names {
		displayNames[name.DeviceSerial] = name.DisplayName
	}
	nameOf := func(serial, detected string) string {
		if serial == "" {
			return builtInStorageName
		}
		if name := displayNames[serial]; name != "" {
			return name
		}
		return detected
	}

	params := StatusParams{
		Now:     time.Now(),
		Roles:   make([]Role, 0, len(roles)),
		Devices: make([]Device, 0, len(roots)),
	}
	for _, root := range roots {
		health := storageutil.CachedDriveHealth(ctx, root.DevicePath)
		serial := deviceSerial(root.Device)
		params.Devices = append(params.Devices, Device{
			Serial:      serial,
			Name:        nameOf(serial, root.Name),
			DevicePath:  root.DevicePath,
			ReplaceSoon: health != nil && health.Verdict == storageutil.HealthReplaceSoon,
		})
	}
	for _, role := range roles {
		params.Roles = append(params.Roles, Role{
			Serial: role.DeviceSerial,
			Role:   role.Role,
			Name:   nameOf(role.DeviceSerial, ""),
		})
		if role.Role != "snapshot-backup" {
			continue
		}
		if _, err := queries.GetActiveBackupJob(ctx, role.DeviceSerial); err == nil {
			params.Receiving = append(params.Receiving, role.DeviceSerial)
		} else if !errors.Is(err, sql.ErrNoRows) {
			return StatusResult{}, fmt.Errorf("read active backup: %w", err)
		}
		check, err := backup.ReadCheck(ctx, queries, role.DeviceSerial)
		if err != nil {
			return StatusResult{}, err
		}
		params.Checks = append(params.Checks, DriveCheck{
			BackupSerial: role.DeviceSerial, CheckedAt: check.CheckedAt, Passed: check.Passed,
		})
		// Status ignores a copy whose source is not a data drive.
		copies, err := backup.DriveCopies(ctx, queries, r.deps.VFSRegistry, role.DeviceSerial)
		if err != nil {
			return StatusResult{}, err
		}
		for _, c := range copies {
			params.Copies = append(params.Copies, Copy{
				BackupSerial: role.DeviceSerial,
				SourceSerial: c.Serial,
				CopiedAt:     c.CompletedAt,
			})
		}
	}
	return Status(params), nil
}

// protectionResponse is the HTTP body for a derived status. The fields match
// protectionutil.StatusResult so the wire format and the swagger model agree.
func protectionResponse(result StatusResult) ProtectionStatus {
	dataDrives := make([]ProtectionDataDrive, 0, len(result.DataDrives))
	for _, drive := range result.DataDrives {
		copies := make([]ProtectionCopy, 0, len(drive.Copies))
		for _, c := range drive.Copies {
			copies = append(copies, ProtectionCopy(c))
		}
		dataDrives = append(dataDrives, ProtectionDataDrive{
			Serial: drive.Serial,
			Name:   drive.Name,
			Level:  string(drive.Level),
			Copies: copies,
		})
	}
	backupDrives := make([]ProtectionBackupDrive, 0, len(result.BackupDrives))
	for _, drive := range result.BackupDrives {
		holds := make([]ProtectionHeldCopy, 0, len(drive.Holds))
		for _, held := range drive.Holds {
			holds = append(holds, ProtectionHeldCopy(held))
		}
		backupDrives = append(backupDrives, ProtectionBackupDrive{
			Serial:     drive.Serial,
			Name:       drive.Name,
			State:      string(drive.State),
			Holds:      holds,
			NewestCopy: drive.NewestCopy,
			LastCheck:  drive.LastCheck,
		})
	}
	return ProtectionStatus{
		Level:         string(result.Level),
		Sentence:      result.Sentence,
		NextStep:      string(result.NextStep),
		Copies:        result.Copies,
		LastCheckedAt: result.LastCheckedAt,
		DataDrives:    dataDrives,
		BackupDrives:  backupDrives,
	}
}

// deviceSerial is the serial a role row is keyed by. The internal drive's is empty.
func deviceSerial(device storageutil.Device) string {
	if device.IsInternal || device.UsbInfo == nil {
		return ""
	}
	return device.UsbInfo.GetSerial()
}

// confirmRestore reads a vault, chat or library restore's body, at most
// maxRestoreRequestBytes, and checks that its password is the auth key of the
// caller's login password, as DELETE /vault and PUT /vault/key do (#3615), so
// a session alone cannot restore. A wrong or empty key is a 403 and a raw
// password a 426; a nil response means it matched.
func (r *adminRouter) confirmRestore(c *gin.Context) (restoreSnapshotBody, *serverutil.Response) {
	var req restoreSnapshotBody
	if failed := bindLimited(c, maxRestoreRequestBytes, &req); failed != nil {
		return req, failed
	}
	return req, r.confirmPassword(c, req.Password)
}

// bindLimited reads a JSON body of at most limit bytes into req. A larger one
// is a 413 and one that does not parse a 400; nil means it was read.
func bindLimited(c *gin.Context, limit int64, req any) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, limit)
	if err := c.ShouldBindJSON(req); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).
				WithError(errors.New("request body too large"))
		}
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	return nil
}

// confirmPassword checks that password is the auth key of the caller's login
// password. A wrong or empty key is a 403 and a raw password a 426; nil means
// it matched.
func (r *adminRouter) confirmPassword(c *gin.Context, password string) *serverutil.Response {
	username, _ := ctxutil.Get[string](c, "username")
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: password,
	})
	switch {
	case err == nil:
		return nil
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.NewResponse().WithStatusCode(http.StatusForbidden).WithError(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	default:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}
}

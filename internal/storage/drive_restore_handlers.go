package storage

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// A replacement Quark restores a household from a backup drive
// (docs/design/backup-drive-restore.md). The three /setup/backup-drives
// routes work only while the Quark has no account, and need no session:
// nobody has one yet. Each checks for accounts itself and answers 409 once
// there is one. The /storage routes below them are for the restored Quark.

// driveRestoreRouter holds the routes a Quark with no account restores from.
type driveRestoreRouter struct {
	deps Deps
}

// NewDriveRestoreRouter returns the first-boot routes under
// /api/v1/setup/backup-drives.
func NewDriveRestoreRouter(deps Deps) serverutil.Router {
	return &driveRestoreRouter{deps: deps}
}

var driveRestoreRefusals = []int{400, 401, 404, 409, 413, 422, 429, 500}

var driveRestoreOps = map[string]serverutil.OperationSpec{
	"GET /setup/backup-drives": {
		Summary:     "List the backup drives a new Quark can restore from",
		Description: "Lists the attached USB drives that hold a Quark's backups, read without their key: kind is restorable (it has a Backup Key slot), no-backup-key (only the Quark that wrote it can open it) or legacy (a folder backup from before restic). lastBackupAt and quarkVersion come from the drive's unauthenticated descriptor and are hints. Nothing is written to any drive. Needs no session and works only while the Quark has no account: 409 with code already_set_up once it has one.",
		Tags:        []string{"setup"},
		Response:    driveRestoreDrivesResponse{},
		Errors:      []int{409, 500},
	},
	"POST /setup/backup-drives/inspect": {
		Summary:         "Check a backup drive before restoring from it",
		Description:     "Unlocks the drive's repository with the 16-word Backup Key, read-only and without a restic lock, and checks the chosen backup in full: the database dump is whole and bound to the household it holds, this build can read its schema, an admin could sign in afterward, and the files fit. Returns what would come back. Nothing is written to the drive or to this Quark. A refusal is a JSON body with error, in plain words, and code: invalid_backup_key (400), wrong_backup_key (401), drive_not_found (404), already_set_up, no_backup_key, legacy_backup, no_complete_backup, not_enough_space with neededBytes and freeBytes, backup_from_newer_version with requiredQuarkVersion (all 409), or backup_unreadable with earlierRuns (422). Shares the sign-in rate limit.",
		Tags:            []string{"setup"},
		Request:         driveRestoreBody{},
		RequestRequired: true,
		RequestDesc:     "The drive, the Backup Key, and the choices made",
		Response:        backup.DriveRestoreSummary{},
		Errors:          driveRestoreRefusals,
	},
	"POST /setup/backup-drives/restore": {
		Summary:         "Restore this Quark from a backup drive",
		Description:     "Makes every check POST /setup/backup-drives/inspect makes, then restores the whole database in one transaction that refuses if an account has appeared: accounts, vaults, chats, albums and settings come back as they were, the old Quark's sessions, sign-in lockouts and running jobs do not, and every backup drive's schedule is paused. It queues a drive-restore job that copies the files without overwriting any, and keeps the Backup Key in the data directory for it. The drive is never written to. After a 202 the Quark has accounts: this route and its siblings answer 409, and the app signs in. Refusals are those of inspect.",
		Tags:            []string{"setup"},
		Request:         driveRestoreBody{},
		RequestRequired: true,
		RequestDesc:     "The drive, the Backup Key, and the choices made",
		ResponseStatus:  202,
		Response:        backup.StartDriveRestoreResult{},
		Errors:          driveRestoreRefusals,
	},
	"GET /storage/drive-restore": {
		Summary:     "Read the restore this Quark came back from",
		Description: "Reports whether this Quark was restored from a backup drive and how the copy of its files is going: phase is copying, interrupted (the copy stopped, usually because the drive was unplugged; retrying its job carries on) or done. restored is false on a Quark that was set up new or whose finished restore an admin has dismissed. checklistDone lists which post-restore checklist steps (backups, sign-in, remote-access, backup-key) an admin has ticked off (#6086), and checklistDismissed is true while a finished restore was dismissed with steps still remaining so Settings > Storage can reopen it.",
		Tags:        []string{"storage"},
		Response:    driveRestoreStatus{},
		Errors:      []int{401, 500},
	},
	"POST /storage/drive-restore/dismiss": {
		Summary:     "Dismiss the finished restore",
		Description: "Stops GET /storage/drive-restore from reporting a restore whose files are all copied. If post-restore checklist items remain undone, checklistDismissed becomes true so Settings > Storage can reopen the checklist until every item is done. 409 while the copy is still going.",
		Tags:        []string{"storage"},
		Response:    driveRestoreStatus{},
		Errors:      []int{401, 409, 500},
	},
	"POST /storage/drive-restore/reopen": {
		Summary:     "Reopen a dismissed post-restore checklist",
		Description: "Brings back a dismissed finished restore's post-restore checklist while items remain undone (#6086). 409 while copying or when no incomplete finished restore exists.",
		Tags:        []string{"storage"},
		Response:    driveRestoreStatus{},
		Errors:      []int{401, 409, 500},
	},
	"PUT /storage/drive-restore/checklist": {
		Summary:         "Tick or uncheck one post-restore checklist item",
		Description:     "Marks one post-restore checklist item (backups, sign-in, remote-access, or backup-key) done or undone (#6086). Marking backup-key done on a restored Quark also records Backup Key confirmation and publishes backup_key_confirmed. 400 for an unknown item, 404 when no restore exists, and 409 while the file copy is still going.",
		Tags:            []string{"storage"},
		Request:         driveRestoreChecklistBody{},
		RequestRequired: true,
		RequestDesc:     "The checklist item id and whether it is done",
		Response:        driveRestoreStatus{},
		Errors:          []int{400, 401, 404, 409, 413, 500},
	},
	"POST /storage/backup-key": {
		Summary:         "Show this Quark's Backup Key",
		Description:     "Returns the 16 words that open this Quark's backup drives on a replacement Quark, making the key on first use. Re-confirms the caller with password, the auth key of the admin's login password, exactly as POST /storage/devices/snapshot-backup/restore-vault takes it: a wrong or missing key is a 403 and a raw password a 426. Shares the sign-in rate limit. The words are a secret: the app shows them once to be written down by hand and never stores them.",
		Tags:            []string{"storage"},
		Request:         restoreSnapshotBody{},
		RequestRequired: true,
		RequestDesc:     "The admin's auth key; deviceSerial and run are ignored",
		Response:        backupKeyResponse{},
		Errors:          []int{400, 401, 403, 413, 426, 429, 500},
	},
	"POST /storage/backup-key/confirm": {
		Summary:     "Confirm that the Backup Key has been written down",
		Description: "Records that an admin verified writing down this Quark's Backup Key (#6086). Never stores the words themselves; binds confirmation to the current Backup Key so rotating or regenerating the key clears it. Also ticks off the Backup Key item on a finished post-restore checklist if one exists, and publishes backup_key_confirmed to admins.",
		Tags:        []string{"storage"},
		Response:    backupKeyConfirmResponse{},
		Errors:      []int{401, 500},
	},
}

func (r *driveRestoreRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/setup/backup-drives", r.listRestoreDrives, serverutil.WithAuthExempt()),
		serverutil.ApiRoute("POST", "/setup/backup-drives/inspect", r.inspectDriveRestore,
			serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
		serverutil.ApiRoute("POST", "/setup/backup-drives/restore", r.startDriveRestore,
			serverutil.WithAuthExempt(), serverutil.WithAuthRateLimit()),
	}, driveRestoreOps)
}

// driveRestoreDrivesResponse lists the backup drives found.
type driveRestoreDrivesResponse struct {
	Drives []backup.DriveRestoreDrive `json:"drives"`
}

// driveRestoreBody is what inspecting and restoring read.
type driveRestoreBody struct {
	// Serial is the backup drive's serial.
	Serial string `json:"serial"`
	// BackupKey is the 16 words, separated by white space.
	BackupKey string `json:"backupKey"`
	// Run is the backup to restore, as runs names it; empty is the newest.
	Run string `json:"run"`
	// MissingToBuiltIn copies the files of a drive that is not attached into
	// a folder on built-in storage instead of leaving them on the backup
	// drive.
	MissingToBuiltIn bool `json:"missingToBuiltIn"`
}

// maxDriveRestoreRequestBytes bounds a body of a serial, a run and 16 words.
const maxDriveRestoreRequestBytes = 4 << 10

func (r *driveRestoreRouter) restoreDeps() backup.DriveRestoreDeps {
	return backup.DriveRestoreDeps{
		Database: r.deps.Database, DBConfig: r.deps.DBConfig, Registry: r.deps.VFSRegistry,
		Storage: r.deps.Storage, DataDir: r.deps.DataDir,
	}
}

// refusalResponse answers a restore that was turned away with its code and
// plain words, and anything else as a server error.
func refusalResponse(err error) *serverutil.Response {
	if refusal, ok := errors.AsType[*backup.DriveRestoreRefusal](err); ok {
		return serverutil.NewResponse().WithStatusCode(refusal.Status).WithData(refusal)
	}
	return serverutil.InternalServerError(err)
}

func (r *driveRestoreRouter) listRestoreDrives(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	drives, err := backup.ListRestoreDrives(c.Request.Context(), r.restoreDeps())
	if err != nil {
		return refusalResponse(err)
	}
	return serverutil.Ok().WithData(driveRestoreDrivesResponse{Drives: drives})
}

func (r *driveRestoreRouter) bind(c *gin.Context) (backup.DriveRestoreRequest, *serverutil.Response) {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return backup.DriveRestoreRequest{}, resp
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxDriveRestoreRequestBytes)
	var body driveRestoreBody
	if err := c.ShouldBindJSON(&body); err != nil {
		if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
			return backup.DriveRestoreRequest{}, serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).
				WithError(errors.New("request body too large"))
		}
		return backup.DriveRestoreRequest{}, serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	return backup.DriveRestoreRequest{
		Serial: body.Serial, BackupKey: body.BackupKey, Run: body.Run, MissingToBuiltIn: body.MissingToBuiltIn,
	}, nil
}

func (r *driveRestoreRouter) inspectDriveRestore(c *gin.Context) *serverutil.Response {
	req, failed := r.bind(c)
	if failed != nil {
		return failed
	}
	summary, err := backup.InspectDriveRestore(c.Request.Context(), r.restoreDeps(), req)
	if err != nil {
		return refusalResponse(err)
	}
	return serverutil.Ok().WithData(summary)
}

func (r *driveRestoreRouter) startDriveRestore(c *gin.Context) *serverutil.Response {
	req, failed := r.bind(c)
	if failed != nil {
		return failed
	}
	result, err := backup.StartDriveRestore(c.Request.Context(), r.restoreDeps(), req)
	// Audited to the log whichever way it ends; the key is never logged.
	if err != nil {
		slog.Warn("restore from backup drive refused", "deviceSerial", req.Serial, "run", req.Run, "error", err)
		return refusalResponse(err)
	}
	slog.Warn("Quark restored from backup drive", "deviceSerial", req.Serial, "run", result.Summary.Run,
		"accounts", result.Summary.Accounts, "jobId", result.JobID)
	return serverutil.Accepted().WithData(result)
}

// The phases GET /storage/drive-restore reports.
const (
	driveRestoreCopying     = "copying"
	driveRestoreInterrupted = "interrupted"
	driveRestoreDone        = "done"
)

// driveRestoreStatus is the restore this Quark came back from.
type driveRestoreStatus struct {
	// Restored is false on a Quark that was set up new, or whose finished
	// restore was dismissed; every other field is then empty unless
	// ChecklistDismissed is true.
	Restored bool `json:"restored"`
	// Phase is copying, interrupted or done.
	Phase        string `json:"phase,omitempty"`
	BackupSerial string `json:"backupSerial,omitempty"`
	DriveName    string `json:"driveName,omitempty"`
	// BackupAt is when the backup that was restored was made.
	BackupAt *time.Time `json:"backupAt,omitempty"`
	// Progress is how much of the files is copied, 0 to 1.
	Progress float64 `json:"progress"`
	// JobID is the copy's job, for retrying one that was interrupted.
	JobID string `json:"jobId,omitempty"`
	// FilesRestored counts the files on this Quark once the copy is done.
	FilesRestored int `json:"filesRestored"`
	// LeftOut names the drives whose files stayed on the backup drive
	// because they were not plugged in.
	LeftOut []string `json:"leftOut"`
	// ChecklistDone lists which post-restore checklist items an admin has
	// ticked off (#6086).
	ChecklistDone []string `json:"checklistDone,omitempty"`
	// ChecklistDismissed is true when an admin dismissed the finished banner
	// while post-restore checklist items remain undone.
	ChecklistDismissed bool `json:"checklistDismissed,omitempty"`
}

func (r *router) driveRestoreStatus(c *gin.Context) (driveRestoreStatus, *backup.DriveRestoreState, error) {
	ctx := c.Request.Context()
	none := driveRestoreStatus{LeftOut: []string{}}
	state, err := backup.ReadDriveRestoreState(ctx, r.deps.Database.Queries)
	if err != nil || state == nil {
		return none, state, err
	}
	if state.Dismissed {
		if state.FinishedAt != nil && !state.AllChecklistDone() {
			leftOut := state.LeftOut
			if leftOut == nil {
				leftOut = []string{}
			}
			checklistDone := state.ChecklistDone
			if checklistDone == nil {
				checklistDone = []string{}
			}
			return driveRestoreStatus{
				Restored:           false,
				DriveName:          state.DriveName,
				FilesRestored:      state.FilesCopied + state.FilesKept,
				LeftOut:            leftOut,
				ChecklistDone:      checklistDone,
				ChecklistDismissed: true,
			}, state, nil
		}
		return none, state, nil
	}
	status := driveRestoreStatus{
		Restored: true, Phase: driveRestoreCopying, BackupSerial: state.BackupSerial, DriveName: state.DriveName,
		BackupAt: &state.BackupAt, JobID: fmt.Sprint(state.JobID), LeftOut: state.LeftOut,
	}
	if status.LeftOut == nil {
		status.LeftOut = []string{}
	}
	if state.FinishedAt != nil {
		status.Phase, status.Progress = driveRestoreDone, 1
		status.FilesRestored = state.FilesCopied + state.FilesKept
		status.ChecklistDone = state.ChecklistDone
		if status.ChecklistDone == nil {
			status.ChecklistDone = []string{}
		}
		return status, state, nil
	}
	if r.deps.JobQueue == nil {
		return status, state, nil
	}
	got, err := r.deps.JobQueue.Get(ctx, jobutil.GetParams{ID: state.JobID})
	switch {
	case errors.Is(err, jobutil.ErrJobNotFound):
		status.Phase = driveRestoreInterrupted
	case err != nil:
		return none, state, err
	default:
		status.Progress = got.Job.Progress
		if got.Job.Status == jobutil.StatusFailed || got.Job.Status == jobutil.StatusCanceled {
			status.Phase = driveRestoreInterrupted
		}
	}
	return status, state, nil
}

func (r *router) getDriveRestore(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	status, _, err := r.driveRestoreStatus(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(status)
}

func (r *adminRouter) dismissDriveRestore(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	status, state, err := (&router{deps: r.deps}).driveRestoreStatus(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if status.Restored && status.Phase != driveRestoreDone {
		return serverutil.Conflict(errors.New("the restore is still copying files"))
	}
	if status.Restored {
		if err := backup.DismissDriveRestore(c.Request.Context(), r.deps.Database.Queries, *state); err != nil {
			return serverutil.InternalServerError(err)
		}
	}
	updated, _, err := (&router{deps: r.deps}).driveRestoreStatus(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(updated)
}

func (r *adminRouter) reopenDriveRestore(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	state, err := backup.ReadDriveRestoreState(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if state == nil || state.FinishedAt == nil {
		return serverutil.Conflict(errors.New("there is no finished restore checklist to reopen"))
	}
	if state.AllChecklistDone() {
		return serverutil.Conflict(errors.New("every item on the post-restore checklist is already done"))
	}
	if state.Dismissed {
		if _, err := backup.ReopenDriveRestore(c.Request.Context(), r.deps.Database.Queries, *state); err != nil {
			return serverutil.InternalServerError(err)
		}
	}
	updated, _, err := (&router{deps: r.deps}).driveRestoreStatus(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(updated)
}

// driveRestoreChecklistBody is what updating a post-restore checklist item reads.
type driveRestoreChecklistBody struct {
	Item string `json:"item"`
	Done bool   `json:"done"`
}

func (r *adminRouter) setDriveRestoreChecklistItem(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req driveRestoreChecklistBody
	if failed := bindLimited(c, maxRestoreRequestBytes, &req); failed != nil {
		return failed
	}
	if !backup.ValidRestoreChecklistItem(req.Item) {
		return serverutil.BadRequest(fmt.Errorf("unknown checklist item %q", req.Item))
	}
	state, err := backup.ReadDriveRestoreState(c.Request.Context(), r.deps.Database.Queries)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if state == nil {
		return serverutil.NotFound(errors.New("this Quark was not restored from a backup drive"))
	}
	if state.FinishedAt == nil {
		return serverutil.Conflict(errors.New("the restore is still copying files"))
	}
	if _, err := backup.SetDriveRestoreChecklistItem(c.Request.Context(), r.deps.Database.Queries, *state, req.Item, req.Done); err != nil {
		return serverutil.InternalServerError(err)
	}
	// Confirming the Backup Key item on a restored Quark satisfies #1 too (#6086).
	if req.Item == backup.ChecklistItemBackupKey && req.Done {
		if _, err := backup.ConfirmBackupKey(c.Request.Context(), r.deps.Database.Queries, r.dataDir()); err != nil {
			return serverutil.InternalServerError(err)
		}
		if r.deps.EventBus != nil {
			r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventBackupKeyConfirmed})
		}
	}
	updated, _, err := (&router{deps: r.deps}).driveRestoreStatus(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(updated)
}

// backupKeyResponse carries the Backup Key's words.
type backupKeyResponse struct {
	// Words are the 16 words, in order.
	Words []string `json:"words"`
}

func (r *adminRouter) showBackupKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	// Nothing goes before this: the words open every backup drive.
	if _, failed := r.confirmRestore(c); failed != nil {
		return failed
	}
	words, err := backup.BackupKeyWords(r.dataDir())
	username, _ := ctxutil.Get[string](c, "username")
	slog.Warn("Backup Key shown", "adminId", apiutil.OptionalCallerID(c), "admin", username, "error", err)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(backupKeyResponse{Words: words})
}

// backupKeyConfirmResponse reports that the Backup Key confirmation was saved.
type backupKeyConfirmResponse struct {
	Confirmed   bool      `json:"confirmed"`
	ConfirmedAt time.Time `json:"confirmedAt"`
}

func (r *adminRouter) confirmBackupKey(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	confirmation, err := backup.ConfirmBackupKey(c.Request.Context(), r.deps.Database.Queries, r.dataDir())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if err := backup.MarkRestoreBackupKeyDone(c.Request.Context(), r.deps.Database.Queries); err != nil {
		return serverutil.InternalServerError(err)
	}
	username, _ := ctxutil.Get[string](c, "username")
	slog.Info("Backup Key confirmed written down", "adminId", apiutil.OptionalCallerID(c), "admin", username)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventBackupKeyConfirmed})
	}
	return serverutil.Ok().WithData(backupKeyConfirmResponse{
		Confirmed:   true,
		ConfirmedAt: confirmation.ConfirmedAt,
	})
}

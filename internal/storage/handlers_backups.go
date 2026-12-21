// Package storage owns USB device management, snapshot backup/restore HTTP routes, and data protection status.
package storage

import (
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"io/fs"
	"log/slog"
)

func (r *adminRouter) startSnapshotBackup(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req struct {
		// "" is built-in storage, so the field is not binding:"required".
		TargetDeviceSerial string   `json:"targetDeviceSerial"`
		SourceSerials      []string `json:"sourceSerials"`
		AcknowledgeHealth  bool     `json:"acknowledgeHealth"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}

	// A target that does not hold the role keeps the role error. A Replace soon
	// target that does is refused until acknowledgeHealth is set.
	if role, err := r.deps.Database.Queries.GetDeviceRole(c.Request.Context(), req.TargetDeviceSerial); err == nil && role == "snapshot-backup" {
		if err := deviceutil.RefuseReplaceSoonTarget(deviceutil.BackupHealthParams{
			Ctx:               c.Request.Context(),
			Storage:           r.deps.Storage,
			Serial:            req.TargetDeviceSerial,
			AcknowledgeHealth: req.AcknowledgeHealth,
		}); err != nil {
			return serverutil.ErrorResponse(err)
		}
	}
	result, err := backup.StartSnapshotBackup(backup.StartSnapshotBackupParams{
		Ctx:                c.Request.Context(),
		Queries:            r.deps.Database.Queries,
		Registry:           r.deps.VFSRegistry,
		Queue:              r.deps.JobQueue,
		UserID:             apiutil.OptionalCallerID(c),
		TargetDeviceSerial: req.TargetDeviceSerial,
		SourceSerials:      req.SourceSerials,
		Storage:            r.deps.Storage,
	})
	var inProgress *backup.BackupInProgressError
	switch {
	case errors.As(err, &inProgress):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrTargetRoleRequired),
		errors.Is(err, backup.ErrTargetNotManaged),
		errors.Is(err, backup.ErrSourceNotDataDrive):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	return serverutil.Accepted().WithData(gin.H{
		"jobId": result.JobID,
	})
}

func (r *router) getSnapshotBackupStatus(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	result, err := backup.GetSnapshotBackupStatus(backup.GetSnapshotBackupStatusParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		JobID:   c.Param("jobId"),
	})
	if errors.Is(err, backup.ErrBackupJobNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Job)
}

func (r *adminRouter) verifySnapshotBackup(c *gin.Context) *serverutil.Response {
	var req verifySnapshotBackupBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	result, err := backup.VerifyBackup(backup.VerifyBackupParams{
		Ctx:          c.Request.Context(),
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: req.DeviceSerial,
		Full:         req.Full,
		Run:          req.Run,
	})
	var notFound *files.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrDriveBusy):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrNoManifest):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.BadRequest(fmt.Errorf("verify failed: %w", err))
	}

	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) listBackupRuns(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := backup.ListDriveRuns(backup.ListDriveRunsParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: c.Query("deviceSerial"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) deleteBackupRun(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req deleteBackupRunBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	result, err := backup.DeleteRun(backup.DeleteRunParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		EventBus:     r.deps.EventBus,
		DeviceSerial: req.DeviceSerial,
		Run:          req.Run,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) getBackupSchedule(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := backup.GetSchedule(backup.GetScheduleParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: c.Query("deviceSerial"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) setBackupSchedule(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req setBackupScheduleBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	result, err := backup.SetSchedule(backup.SetScheduleParams{
		Ctx:           c.Request.Context(),
		Queries:       r.deps.Database.Queries,
		Registry:      r.deps.VFSRegistry,
		Queue:         r.deps.JobQueue,
		Storage:       r.deps.Storage,
		EventBus:      r.deps.EventBus,
		DeviceSerial:  req.DeviceSerial,
		Cadence:       req.Cadence,
		SourceSerials: req.SourceSerials,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) restoreSnapshotFiles(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req restoreSnapshotFilesBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}

	result, err := backup.StartRestoreFiles(backup.StartRestoreFilesParams{
		Ctx:              c.Request.Context(),
		Queries:          r.deps.Database.Queries,
		Registry:         r.deps.VFSRegistry,
		Queue:            r.deps.JobQueue,
		UserID:           apiutil.OptionalCallerID(c),
		BackupSerial:     req.DeviceSerial,
		MissingToBuiltIn: req.MissingToBuiltIn,
		Run:              req.Run,
		Storage:          r.deps.Storage,
	})
	var notFound *files.NotFoundError
	switch {
	case errors.Is(err, backup.ErrRestoreRoleRequired):
		return serverutil.BadRequest(err)
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrRestoreDevicesMissing):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(result)
}

func (r *adminRouter) restoreSnapshotChat(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore replaces every account's chat keys.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := apiutil.OptionalCallerID(c)

	result, err := backup.RestoreChat(backup.RestoreChatParams{
		Ctx:          c.Request.Context(),
		LiveDB:       r.deps.Database.Db,
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: req.DeviceSerial,
		Run:          req.Run,
	})
	// Audited to the log, as the vault restore is, whichever way it ends.
	if err != nil {
		slog.Warn("chat restore from snapshot backup refused",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", req.Run, "error", err)
	} else {
		slog.Warn("chat restored from snapshot backup",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", result.Run,
			"channels", result.Channels, "messages", result.Messages, "unmatchedUsers", result.UnmatchedUsers)
	}

	var notFound *files.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrChatNotEmpty), errors.Is(err, backup.ErrBackupAccountMismatch),
		errors.Is(err, backup.ErrBackupGroupMismatch):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrChatBackupVersion), errors.Is(err, backup.ErrChatRestoreRoleRequired),
		errors.Is(err, backup.ErrBackupNotFromThisQuark):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	// The restore is committed: a failure to tell the clients leaves them
	// to their next reload, not the request.
	if err := chat.PublishChannelsChanged(chat.PublishChannelsChangedParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus,
	}); err != nil {
		slog.Warn("chat restored, but its channels could not be announced", "error", err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) restoreSnapshotVault(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore puts a vault under every account.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := apiutil.OptionalCallerID(c)

	result, err := backup.RestoreVault(backup.RestoreVaultParams{
		Ctx:          c.Request.Context(),
		LiveDB:       r.deps.Database.Db,
		Queries:      r.deps.Database.Queries,
		Registry:     r.deps.VFSRegistry,
		DeviceSerial: req.DeviceSerial,
		Run:          req.Run,
	})
	// Audited to the log, as the account deletion is, whichever way it ends.
	if err != nil {
		slog.Warn("vault restore from snapshot backup refused",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", req.Run, "error", err)
	} else {
		slog.Warn("vault restored from snapshot backup",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", result.Run,
			"accounts", result.RestoredAccounts, "items", result.Items)
	}

	var notFound *files.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrVaultNotEmpty), errors.Is(err, backup.ErrVaultAccountMissing),
		errors.Is(err, backup.ErrVaultKeyExists):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrVaultBackupVersion), errors.Is(err, backup.ErrVaultBackupInvalid),
		errors.Is(err, backup.ErrVaultRestoreRoleRequired), errors.Is(err, backup.ErrBackupNotFromThisQuark):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	// Every session open on a restored account holds what it had before, if
	// anything; this is its cue to load the restored vault.
	for _, userID := range result.RestoredUserIDs {
		vault.PublishChanged(vault.PublishChangedParams{EventBus: r.deps.EventBus, UserID: userID})
	}
	return serverutil.Ok().WithData(result)
}

func (r *adminRouter) restoreSnapshotLibrary(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore replaces every account's settings.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := apiutil.OptionalCallerID(c)

	result, err := backup.RestoreLibrary(backup.RestoreLibraryParams{
		RestoreVaultParams: backup.RestoreVaultParams{
			Ctx:          c.Request.Context(),
			LiveDB:       r.deps.Database.Db,
			Queries:      r.deps.Database.Queries,
			Registry:     r.deps.VFSRegistry,
			DeviceSerial: req.DeviceSerial,
			Run:          req.Run,
		},
		Storage: r.deps.Storage,
	})
	// Audited to the log, as the chat restore is, whichever way it ends.
	if err != nil {
		slog.Warn("library restore from snapshot backup refused",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", req.Run, "error", err)
	} else {
		slog.Warn("library restored from snapshot backup",
			"adminId", adminID, "admin", username, "deviceSerial", req.DeviceSerial, "run", result.Run,
			"albums", result.Albums, "favorites", result.Favorites, "settings", result.Settings,
			"unattachedDriveItems", result.UnattachedDriveItems, "unmatchedUsers", result.UnmatchedUsers)
	}

	var notFound *files.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrLibraryNotEmpty), errors.Is(err, backup.ErrBackupAccountMismatch):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrLibraryBackupVersion), errors.Is(err, backup.ErrLibraryRestoreRoleRequired),
		errors.Is(err, backup.ErrBackupNotFromThisQuark):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

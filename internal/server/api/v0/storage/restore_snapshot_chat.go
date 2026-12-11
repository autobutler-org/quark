package v0_storage

import (
	"errors"
	"io/fs"
	"log/slog"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) restoreSnapshotChat(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore replaces every account's chat keys.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := v0.OptionalCallerID(c)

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

	var notFound *fileutil.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrChatNotEmpty):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrChatBackupVersion), errors.Is(err, backup.ErrChatRestoreRoleRequired),
		errors.Is(err, backup.ErrBackupNotFromThisQuark):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	// The restore is committed: a failure to tell the clients leaves them
	// to their next reload, not the request.
	if err := chatutil.PublishChannelsChanged(chatutil.PublishChannelsChangedParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus,
	}); err != nil {
		slog.Warn("chat restored, but its channels could not be announced", "error", err)
	}
	return serverutil.Ok().WithData(result)
}

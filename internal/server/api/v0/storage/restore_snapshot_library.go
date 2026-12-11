package v0_storage

import (
	"errors"
	"io/fs"
	"log/slog"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) restoreSnapshotLibrary(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore replaces every account's settings.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := v0.OptionalCallerID(c)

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

	var notFound *fileutil.NotFoundError
	switch {
	case errors.As(err, &notFound), errors.Is(err, fs.ErrNotExist), errors.Is(err, backup.ErrNoSnapshot),
		errors.Is(err, backup.ErrRunNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, backup.ErrLibraryNotEmpty):
		return serverutil.Conflict(err)
	case errors.Is(err, backup.ErrLibraryBackupVersion), errors.Is(err, backup.ErrLibraryRestoreRoleRequired),
		errors.Is(err, backup.ErrBackupNotFromThisQuark):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

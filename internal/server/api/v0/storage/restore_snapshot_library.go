package v0_storage

import (
	"errors"
	"io/fs"
	"log/slog"
	"net/http"

	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// restoreSnapshotLibrary godoc
// @Summary Restore albums, favorites and account settings from a snapshot backup
// @Description Re-confirms the caller with password, which carries the auth key of the admin's login password, exactly as POST /storage/devices/snapshot-backup/restore-chat takes it; a wrong or missing key is a 403, a raw password is a 426, and nothing is restored. Shares the sign-in rate limit, and the body is at most 1 KiB.
// @Description Then restores the library backup a snapshot wrote into one run on the drive, which must have the snapshot-backup role: run, a folder under backups/, or the newest complete run when it is empty. The answer names the run.
// @Description The restore replaces an empty library: one where no account has an album of its own or a favorite. The empty Favorites album each account starts with does not count. A Quark that already has albums or favorites is refused, and a refused or failed restore changes nothing. An account's settings are replaced by the ones the backup has for it.
// @Description The backup does not carry accounts. Every account it names is matched by username on this Quark; unmatchedUsers names the ones that are not here, whose albums, favorites and settings are not restored.
// @Description A favorite or album item names its photo's drive. One whose drive the run's manifest names, and which is now attached under another serial, is rewritten to that serial. One whose drive is not attached is kept as it is and counted in unattachedDriveItems.
// @Description Also refused, changing nothing, when this Quark did not write the backup: its MAC is another Quark's, the file changed after the snapshot, or it has no MAC. Every snapshot this Quark writes has one.
// @Description Every attempt past the password check is written to the server log.
// @Tags storage
// @Accept json
// @Produce json
// @Param body body restoreSnapshotBody true "The backup drive, the run, and the admin's auth key"
// @Success 200 {object} backup.LibraryImportResult
// @Failure 400 {object} serverutil.Response "bad request, a drive without the snapshot-backup role, a backup this version cannot read, or a backup this Quark did not write"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "password is not the caller's auth key"
// @Failure 404 {object} serverutil.Response "the device is not attached, holds no complete run or none of that name, or the run holds no library backup"
// @Failure 409 {object} serverutil.Response "an account already has albums or favorites"
// @Failure 413 {object} serverutil.Response "a body over 1 KiB"
// @Failure 426 {object} serverutil.Response "password is a raw password: the app is too old"
// @Failure 429 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Failure 501 {object} serverutil.Response "the Quark runs on PostgreSQL"
// @Security BearerAuth
// @Router /storage/devices/snapshot-backup/restore-library [post]
func restoreSnapshotLibrary(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok || deps.Database() == nil {
		return serverutil.InternalServerError(nil)
	}

	// Nothing goes before this: a restore replaces every account's settings.
	req, failed := confirmRestore(c, deps)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID, _ := ctxutil.Get[int64](c, "userID")

	result, err := backup.RestoreLibrary(backup.RestoreLibraryParams{
		RestoreVaultParams: backup.RestoreVaultParams{
			Ctx:          c.Request.Context(),
			LiveDB:       deps.Database().Db,
			Queries:      deps.Database().Queries,
			Registry:     deps.VFSRegistry(),
			DeviceSerial: req.DeviceSerial,
			Run:          req.Run,
		},
		Storage: deps.StorageService(),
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
	case errors.Is(err, backup.ErrDatabaseBackedUpSeparately):
		return serverutil.NewResponse().WithStatusCode(http.StatusNotImplemented).WithError(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

var restoreSnapshotLibraryRoute = serverutil.ApiRoute(
	"POST", "/storage/devices/snapshot-backup/restore-library", restoreSnapshotLibrary,
)

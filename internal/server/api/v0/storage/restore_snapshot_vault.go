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
	"github.com/autobutler-org/quark/pkg/util/vaultutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) restoreSnapshotVault(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	// Nothing goes before this: a restore puts a vault under every account.
	req, failed := r.confirmRestore(c)
	if failed != nil {
		return failed
	}
	username, _ := ctxutil.Get[string](c, "username")
	adminID := v0.OptionalCallerID(c)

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

	var notFound *fileutil.NotFoundError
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
		vaultutil.PublishChanged(vaultutil.PublishChangedParams{EventBus: r.deps.EventBus, UserID: userID})
	}
	return serverutil.Ok().WithData(result)
}

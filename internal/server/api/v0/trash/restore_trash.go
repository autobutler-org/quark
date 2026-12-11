package v0_trash

import (
	"context"
	"log/slog"
	"path"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

func (r *router) restoreTrash(c *gin.Context) *serverutil.Response {
	req, err := bindTrashItems(c.ShouldBindJSON)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Every item is checked before any is restored, the way the restore
	// checks the batch itself (#1905).
	device := r.trashDevice(c, req.Serial)
	for _, item := range req.Items {
		recorded, err := trashutil.ReadEntry(trashutil.ReadEntryParams{
			Device:    device,
			TrashName: item.TrashName,
		})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		entry := recorded.Entry
		if !access.CanSeeTrash(req.Serial, item.TrashName, entry.OriginalPath, entry.TrashedBy) {
			return serverutil.NotFound(storageutil.ErrTrashItemNotFound)
		}
		destination := path.Dir(path.Join(entry.OriginalPath, item.Path))
		if !access.Check(req.Serial, destination, accessutil.Write).Allowed {
			return serverutil.Forbidden(v0.ErrReadOnly)
		}
	}

	result, err := trashutil.Restore(trashutil.RestoreParams{
		Device:   device,
		Items:    req.Items,
		EventBus: r.deps.EventBus,
	})
	// Access rows come back out with each item, including the ones a failed
	// batch restored before it stopped (#1905).
	for _, item := range result.Restored {
		if _, rowErr := accessutil.MoveRows(accessutil.MoveRowsParams{
			Ctx:       context.WithoutCancel(c.Request.Context()),
			Database:  r.deps.Database,
			EventBus:  r.deps.EventBus,
			OldSerial: req.Serial,
			OldPath:   item.Source,
			NewSerial: req.Serial,
			NewPath:   item.Path,
		}); rowErr != nil {
			slog.Error("trash: could not carry access rows out of the trash", "from", item.Source, "to", item.Path, "err", rowErr)
		}
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	paths := make([]string, len(result.Restored))
	for i, item := range result.Restored {
		paths[i] = item.Path
	}
	return serverutil.Ok().WithData(restoreTrashResponse{
		RestoredPaths: paths,
	})
}

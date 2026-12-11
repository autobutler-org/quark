package v0_trash

import (
	"context"
	"errors"
	"log/slog"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

func (r *router) emptyTrash(c *gin.Context) *serverutil.Response {
	var req emptyTrashRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	device := r.trashDevice(c, req.Serial)
	var deleted int
	var removed []string
	var emptyErr error
	if access.Principal().IsAdmin {
		result, err := trashutil.Empty(trashutil.EmptyParams{
			Device:   device,
			EventBus: r.deps.EventBus,
		})
		deleted, removed, emptyErr = result.Deleted, result.Removed, err
	} else {
		// A non-admin empties only what they could delete one item at a time
		// (#1905); everyone else's items stay.
		listed, err := trashutil.List(trashutil.ListParams{Device: device})
		if err != nil {
			return serverutil.ErrorResponse(err)
		}
		refs := make([]storageutil.TrashRef, 0, len(listed.Items))
		for _, item := range listed.Items {
			if access.CanSeeTrash(req.Serial, item.TrashName, item.OriginalPath, item.TrashedBy) &&
				access.CanDeleteTrash(req.Serial, item.OriginalPath, item.TrashedBy) {
				refs = append(refs, storageutil.TrashRef{TrashName: item.TrashName})
			}
		}
		if len(refs) > 0 {
			result, err := trashutil.Delete(trashutil.DeleteParams{
				Device:   device,
				Items:    refs,
				EventBus: r.deps.EventBus,
			})
			deleted, removed, emptyErr = result.Deleted, result.Removed, err
		}
	}

	if _, rowErr := accessutil.DeleteRows(accessutil.DeleteRowsParams{
		Ctx:          context.WithoutCancel(c.Request.Context()),
		Database:     r.deps.Database,
		EventBus:     r.deps.EventBus,
		DeviceSerial: req.Serial,
		Paths:        removed,
	}); rowErr != nil {
		slog.Error("trash: could not delete access rows", "paths", removed, "err", rowErr)
	}
	if emptyErr != nil {
		return serverutil.ErrorResponse(emptyErr)
	}
	return serverutil.Ok().WithData(deletedResponse{
		Deleted: deleted,
	})
}

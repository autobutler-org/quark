package photos

import (
	"errors"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// installMapPackRequest names the catalog pack to install.
type installMapPackRequest struct {
	// PackID is a pack GET /photos/map-packs lists.
	PackID string `json:"packId" binding:"required"`
}

// installMapPackResponse is the queued install job.
type installMapPackResponse struct {
	JobID int64 `json:"jobId"`
}

// listMapPacksResponse is the catalog and the installed pack.
type listMapPacksResponse struct {
	Packs []MapPack `json:"packs"`
	// Installed is null when there is no pack.
	Installed *InstalledMapPack `json:"installed"`
}

func (r *router) getMapPack(c *gin.Context) *serverutil.Response {
	status, err := r.deps.MapPacks.Status()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(status)
}

func (r *adminRouter) listMapPacks(c *gin.Context) *serverutil.Response {
	status, err := r.deps.MapPacks.Status()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	packs, err := r.deps.MapPacks.Catalog(c.Request.Context())
	if errors.Is(err, ErrMapCatalogUnavailable) {
		return serverutil.ServiceUnavailable(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(listMapPacksResponse{Packs: packs, Installed: status.Installed})
}

func (r *adminRouter) installMapPack(c *gin.Context) *serverutil.Response {
	var req installMapPackRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	jobID, err := r.deps.MapPacks.StartInstall(c.Request.Context(), r.deps.JobQueue, req.PackID, apiutil.OptionalCallerID(c))
	switch {
	case errors.Is(err, ErrUnknownMapPack):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrMapCatalogUnavailable):
		return serverutil.ServiceUnavailable(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Accepted().WithData(installMapPackResponse{JobID: jobID})
}

func (r *adminRouter) removeMapPack(c *gin.Context) *serverutil.Response {
	if err := r.deps.MapPacks.Remove(r.deps.EventBus); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(MapPackStatus{})
}

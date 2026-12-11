package v0_photos

import (
	"fmt"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) createCollage(c *gin.Context) *serverutil.Response {
	var req createCollageRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	borderColor, err := parseHexColor(req.BorderColor)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	tiles := make([]photoutil.CollageTile, len(req.Tiles))
	sources := make([]photoutil.MontageSource, len(req.Tiles))
	for i, tile := range req.Tiles {
		sources[i] = photoutil.MontageSource{Serial: tile.Serial, RelPath: tile.RelPath}
		tiles[i] = photoutil.CollageTile{Rect: tile.Rect.norm(), Source: sources[i]}
		if tile.Crop != nil {
			crop := tile.Crop.norm()
			tiles[i].Crop = &crop
		}
	}
	access, view, denied := r.checkMontageAccess(c, sources, req.DestDir)
	if denied != nil {
		return denied
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	var queries db.Querier
	if r.deps.Database != nil {
		queries = r.deps.Database.Queries
	}
	result, err := photoutil.RenderCollage(photoutil.RenderCollageParams{
		Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, Queries: queries,
		EventBus: r.deps.EventBus, Tiles: tiles, Width: req.Width, Height: req.Height,
		Border: req.Border, BorderColor: borderColor, DestDir: req.DestDir,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	// The collage landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, result.Serial, result.RelPath)
	r.carryMontageMarks(c, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

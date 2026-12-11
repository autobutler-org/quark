package v0_photos

import (
	"fmt"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) createAnimation(c *gin.Context) *serverutil.Response {
	var req createAnimationRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	sources := make([]photoutil.MontageSource, len(req.Photos))
	for i, p := range req.Photos {
		sources[i] = photoutil.MontageSource{Serial: p.Serial, RelPath: p.RelPath}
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
	result, err := photoutil.RenderAnimation(photoutil.RenderAnimationParams{
		Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, Queries: queries,
		EventBus: r.deps.EventBus, Sources: sources,
		FrameDelay: time.Duration(req.FrameDelayMs) * time.Millisecond,
		Bounce:     req.Bounce, LongSide: req.LongSide, DestDir: req.DestDir,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	// The animation landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, result.Serial, result.RelPath)
	r.carryMontageMarks(c, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

package v0_photos

import (
	"fmt"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// createAnimation godoc
// @Summary Make an animated GIF from photos
// @Description Plays 2 to 30 photos in the order given as a new GIF that repeats forever, named after the first photo ("IMG_1 animation.gif"), numbered when taken, beside the first photo or in destDir on its device. Each photo shows for frameDelayMs (20 to 10000). With bounce the photos play forward and then back. The frame is the first photo's shape, at most longSide pixels (at most and by default 1080); the others are scaled to cover it and centered. A photo the Quark cannot decode (a HEIC) is left out and listed in skipped; the source photos are not changed. Needs read access on every photo and write access on the folder. The caller's own private photo answers 404 while their private collection is locked, and the saved file carries the archive and private marks of its sources.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body createAnimationRequest true "The animation"
// @Success 200 {object} montageResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the animation"
// @Failure 422 {object} serverutil.Response "Fewer than two photos could be decoded"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/animation [post]
func createAnimation(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req createAnimationRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request: %w", err))
	}
	sources := make([]photoutil.MontageSource, len(req.Photos))
	for i, p := range req.Photos {
		sources[i] = photoutil.MontageSource{Serial: p.Serial, RelPath: p.RelPath}
	}
	access, view, denied := checkMontageAccess(c, deps, sources, req.DestDir)
	if denied != nil {
		return denied
	}
	release, busy := acquireDecode(c, deps)
	if busy != nil {
		return busy
	}
	defer release()

	result, err := photoutil.RenderAnimation(photoutil.RenderAnimationParams{
		Ctx: c.Request.Context(), Registry: deps.VFSRegistry(), Queries: deps.Database().Queries,
		EventBus: deps.EventBus(), Sources: sources,
		FrameDelay: time.Duration(req.FrameDelayMs) * time.Millisecond,
		Bounce:     req.Bounce, LongSide: req.LongSide, DestDir: req.DestDir,
	})
	if err != nil {
		return montageError(err)
	}
	// The animation landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, result.Serial, result.RelPath)
	carryMontageMarks(c, deps, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

var createAnimationRoute = serverutil.ApiRoute("POST", "/photos/animation", createAnimation)

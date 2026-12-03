package v0_photos

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// createCollage godoc
// @Summary Make a collage from photos
// @Description Draws 2 to 9 photos into tiles and saves the result as a new JPEG named after the first photo ("IMG_1 collage.jpg"), numbered when taken, beside the first tile's photo or in destDir on its device. Each tile's rect is where it sits in fractions of the collage, which is width × height pixels (at most 4096 a side) with a border pixels wide around and between the tiles; crop is the part of the photo, as the library shows it, in fractions of the photo, and null is the centered part with the tile's shape. A photo the Quark cannot decode (a HEIC) leaves its tile the border color and is listed in skipped; the source photos are not changed. Needs read access on every photo and write access on the folder. The caller's own private photo answers 404 while their private collection is locked, and the saved file carries the archive and private marks of its sources.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body createCollageRequest true "The collage"
// @Success 200 {object} montageResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 409 {object} serverutil.Response "No free name for the collage"
// @Failure 422 {object} serverutil.Response "No photo could be decoded"
// @Failure 503 {object} serverutil.Response "Server busy, retry"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/collage [post]
func createCollage(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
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
	access, view, denied := checkMontageAccess(c, deps, sources, req.DestDir)
	if denied != nil {
		return denied
	}
	release, busy := acquireDecode(c, deps)
	if busy != nil {
		return busy
	}
	defer release()

	result, err := photoutil.RenderCollage(photoutil.RenderCollageParams{
		Ctx: c.Request.Context(), Registry: deps.VFSRegistry(), Queries: deps.Database().Queries,
		EventBus: deps.EventBus(), Tiles: tiles, Width: req.Width, Height: req.Height,
		Border: req.Border, BorderColor: borderColor, DestDir: req.DestDir,
	})
	if err != nil {
		return montageError(err)
	}
	// The collage landed under a name nothing had, so its owner row never
	// lands on an existing file.
	accessutil.RecordOwner(c.Request.Context(), deps.Database(), access, result.Serial, result.RelPath)
	carryMontageMarks(c, deps, view, sources, result.Serial, result.RelPath)
	return montageOk(result.Serial, result.RelPath, result.Skipped)
}

var createCollageRoute = serverutil.ApiRoute("POST", "/photos/collage", createCollage)

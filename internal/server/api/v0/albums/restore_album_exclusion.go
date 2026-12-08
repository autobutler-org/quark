package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// restoreAlbumExclusion godoc
// @Summary Put a photo back in a collection
// @Description Undoes taking a photo out of one of the caller's rule-based collections (#3570): the photo is in it again while its rules keep it. For an album that fills itself (#3568), its auto-add rule puts the photo back at once when it matches. A photo that was not taken out changes nothing.
// @Tags albums
// @Accept json
// @Param id path int true "Album ID"
// @Param body body addPhotoRequest true "Photo reference"
// @Success 204 {object} serverutil.Response "No Content"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found: no collection or self-filling album of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/exclusions [delete]
func restoreAlbumExclusion(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil || req.RelPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	album, resp := loadExcluding(c, deps, id)
	if resp != nil {
		return resp
	}
	if err := collectionutil.Restore(collectionutil.ExclusionParams{
		Ctx:          c.Request.Context(),
		Queries:      deps.Database().Queries,
		AlbumID:      album.ID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if album.AutoAdd.Valid {
		fillNow(c, deps, album.ID)
	}
	return serverutil.Ok().WithStatusCode(204)
}

var restoreAlbumExclusionRoute = serverutil.ApiRoute(
	"DELETE", "/albums/:id/exclusions", restoreAlbumExclusion,
)

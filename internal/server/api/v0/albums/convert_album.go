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

// convertAlbum godoc
// @Summary Convert a collection into an ordinary album
// @Description Makes one of the caller's rule-based collections (#3570) an ordinary album holding, as album items, the photos it holds now that the caller can open. Its rules and the photos taken out of it are dropped, and photos added later that the rules would have kept stay out. No file is copied or moved.
// @Tags albums
// @Produce json
// @Param id path int true "Album ID"
// @Success 200 {object} AlbumJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found: no collection of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/convert [post]
func convertAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	album, resp := loadCollection(c, deps, id)
	if resp != nil {
		return resp
	}
	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := collectionutil.Convert(collectionutil.ConvertParams{
		ListParams: collectionListParams(c, deps, access, view, album),
		DB:         deps.Database().Db,
	})
	if err != nil {
		return collectionError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).
		WithData(toAlbumJSON(result.Album, countItems(c, deps, access, view, result.Album)))
}

var convertAlbumRoute = serverutil.ApiRoute(
	"POST", "/albums/:id/convert", convertAlbum,
)

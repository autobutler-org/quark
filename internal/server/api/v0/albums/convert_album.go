package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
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
func (r *router) convertAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	album, resp := r.loadCollection(c, id)
	if resp != nil {
		return resp
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	result, err := collectionutil.Convert(collectionutil.ConvertParams{
		ListParams: r.collectionListParams(c, access, view, album),
		DB:         r.deps.Database.Db,
	})
	if err != nil {
		return collectionError(err)
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

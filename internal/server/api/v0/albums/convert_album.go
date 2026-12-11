package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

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
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

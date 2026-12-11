package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) restoreAlbumExclusion(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil || req.RelPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	album, resp := r.loadExcluding(c, id)
	if resp != nil {
		return resp
	}
	if err := collectionutil.Restore(collectionutil.ExclusionParams{
		Ctx:          c.Request.Context(),
		Queries:      r.deps.Database.Queries,
		AlbumID:      album.ID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	if album.AutoAdd.Valid {
		r.fillNow(c, album.ID)
	}
	return serverutil.Ok().WithStatusCode(204)
}

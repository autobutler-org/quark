package v0_albums

import (
	"context"
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) removePhotoFromAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req addPhotoRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	relPath := accessutil.Canonical(req.RelPath)
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	album, resp := loadAlbum(c.Request.Context(), r.deps.Database.Queries, v0.OptionalCallerID(c), id)
	if resp == nil {
		resp = forbidSystemAlbum(album)
	}
	if resp != nil {
		return resp
	}

	if album.Rules.Valid || album.AutoAdd.Valid {
		// Excluded first, so an auto-add sweep running now cannot put the
		// photo back between the two statements.
		err = collectionutil.Exclude(collectionutil.ExclusionParams{
			Ctx:          c.Request.Context(),
			Queries:      r.deps.Database.Queries,
			AlbumID:      id,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err == nil && !album.Rules.Valid {
		err = r.deps.Database.Queries.RemovePhotoFromAlbum(context.Background(), db.RemovePhotoFromAlbumParams{
			AlbumID:      id,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithStatusCode(204)
}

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
	"github.com/autobutler-org/quark/pkg/util/sqlutil"

	"github.com/gin-gonic/gin"
)

// addPhotoToAlbum godoc
// @Summary Add a photo to an album
// @Description Adds a photo (by device serial + relative path) to an album. Idempotent: a photo already in the album
// @Description answers 200 rather than 201, so the client can say nothing changed. Needs read access on the photo.
// @Tags albums
// @Accept json
// @Produce json
// @Param id path int true "Album ID"
// @Param body body addPhotoRequest true "Photo reference"
// @Success 200 {object} AlbumItemJSON "Already in the album"
// @Success 201 {object} AlbumItemJSON "Added"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: a system album or a collection, whose photos follow its rules"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/items [post]
func (r *router) addPhotoToAlbum(c *gin.Context) *serverutil.Response {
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

	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(req.DeviceSerial, relPath, accessutil.Read).Readable {
		return serverutil.NotFound(v0.ErrPhotoNotFound)
	}

	album, err := r.deps.Database.Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: id, UserID: v0.OptionalCallerID(c)})
	if err != nil {
		return serverutil.NotFound(errAlbumNotFound)
	}
	if resp := forbidPicking(album); resp != nil {
		return resp
	}

	member, err := inAlbum(r.deps.Database.Queries, album, req.DeviceSerial, relPath)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	status := 201
	if member {
		status = 200
	}

	item, err := r.deps.Database.Queries.AddPhotoToAlbum(context.Background(), db.AddPhotoToAlbumParams{
		AlbumID:      id,
		DeviceSerial: req.DeviceSerial,
		RelPath:      relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if album.AutoAdd.Valid {
		if err := collectionutil.Restore(collectionutil.ExclusionParams{
			Ctx:          c.Request.Context(),
			Queries:      r.deps.Database.Queries,
			AlbumID:      album.ID,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		}); err != nil {
			return serverutil.InternalServerError(err)
		}
	}

	return serverutil.Ok().WithStatusCode(status).WithData(AlbumItemJSON{
		ID:           item.ID,
		AlbumID:      item.AlbumID,
		DeviceSerial: item.DeviceSerial,
		RelPath:      item.RelPath,
		AddedAt:      sqlutil.FormatTime(item.AddedAt),
		AutoAdded:    item.AutoAdded,
	})
}

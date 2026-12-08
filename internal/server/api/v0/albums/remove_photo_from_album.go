package v0_albums

import (
	"context"
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// removePhotoFromAlbum godoc
// @Summary Remove a photo from an album
// @Description Removes the album membership pointer. Does not delete the photo from disk. In a rule-based collection (#3570) it takes the photo out of the collection whatever its rules say, until DELETE /albums/{id}/exclusions puts it back. In an album that fills itself (#3568) it also keeps the auto-add rule from putting the photo back.
// @Tags albums
// @Accept json
// @Produce json
// @Param id path int true "Album ID"
// @Param body body addPhotoRequest true "Photo reference"
// @Success 204 {object} serverutil.Response "No Content"
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: system album"
// @Failure 404 {object} serverutil.Response "Not Found: no album of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/items [delete]
func removePhotoFromAlbum(c *gin.Context) *serverutil.Response {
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

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	album, resp := loadAlbum(c.Request.Context(), deps.Database().Queries, callerID(c), id)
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
			Queries:      deps.Database().Queries,
			AlbumID:      id,
			DeviceSerial: req.DeviceSerial,
			RelPath:      relPath,
		})
	}
	if err == nil && !album.Rules.Valid {
		err = deps.Database().Queries.RemovePhotoFromAlbum(context.Background(), db.RemovePhotoFromAlbumParams{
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

var removePhotoFromAlbumRoute = serverutil.ApiRoute(
	"DELETE", "/albums/:id/items", removePhotoFromAlbum,
)

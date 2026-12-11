package v0_favorites

import (
	"errors"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// isFavorite godoc
// @Summary Check if a photo is favorited
// @Description Returns whether the specified photo is in the caller's own favorites. Needs read access on the photo.
// @Tags favorites
// @Produce json
// @Param serial query string false "Device serial"
// @Param relPath query string true "Relative path to the photo"
// @Success 200 {object} favoriteResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/favorite [get]
func (r *router) isFavorite(c *gin.Context) *serverutil.Response {
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}
	serial := c.Query("serial")

	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, serial, relPath, accessutil.Read, v0.ErrPhotoNotFound); resp != nil {
		return resp
	}

	fav, err := r.deps.Database.Queries.IsFavorite(c.Request.Context(), db.IsFavoriteParams{
		UserID:       access.Principal().UserID,
		DeviceSerial: serial,
		RelPath:      relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(favoriteResponse{
		IsFavorite: fav,
	})
}

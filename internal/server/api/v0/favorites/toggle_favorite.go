package v0_favorites

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// toggleFavorite godoc
// @Summary Toggle a photo favorite
// @Description Adds the photo to the caller's own favorites if not already favorited; removes it otherwise. Needs read access on the photo.
// @Tags favorites
// @Accept json
// @Produce json
// @Param body body favoriteRequest true "Photo reference"
// @Success 200 {object} favoriteResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/favorite [post]
func (r *router) toggleFavorite(c *gin.Context) *serverutil.Response {
	var req favoriteRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	if req.RelPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := v0.CheckAccess(access, req.DeviceSerial, req.RelPath, accessutil.Read, v0.ErrPhotoNotFound); resp != nil {
		return resp
	}

	isFav, err := favoritesutil.ToggleFavorite(
		c.Request.Context(),
		r.deps.Database.Queries,
		access.Principal().UserID,
		req.DeviceSerial,
		req.RelPath,
	)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithData(favoriteResponse{
		IsFavorite: isFav,
	})
}

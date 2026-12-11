package v0_favorites

import (
	"errors"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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

package v0_favorites

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/gin-gonic/gin"
)

// listFavorites godoc
// @Summary List all favorited photos
// @Description Returns the photos the caller has favorited and can still read, newest first, leaving out the ones in the caller's private collection. Every account has its own favorites, admins included.
// @Tags favorites
// @Produce json
// @Success 200 {array} favoriteItemJSON
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/favorites [get]
func (r *router) listFavorites(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	items, err := r.deps.Database.Queries.ListFavorites(c.Request.Context(), access.Principal().UserID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result := make([]favoriteItemJSON, 0, len(items))
	for _, item := range items {
		// A private photo is out of the caller's favorites as it is out of
		// their albums (#3499); an archived one stays.
		if !access.Check(item.DeviceSerial, item.RelPath, accessutil.Read).Readable ||
			!view.InAlbums(item.DeviceSerial, item.RelPath) {
			continue
		}
		result = append(result, favoriteItemJSON{
			DeviceSerial: item.DeviceSerial,
			RelPath:      item.RelPath,
			CreatedAt:    sqlutil.FormatTime(item.CreatedAt),
		})
	}

	return serverutil.Ok().WithData(result)
}

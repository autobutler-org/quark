package v0_albums

import (
	"context"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// listAlbums godoc
// @Summary List all photo albums
// @Description Returns the caller's own photo albums as a flat list, creating their Favorites album on first use. Admins see only their own albums too. Use ?tree=true to get a nested tree.
// @Tags albums
// @Produce json
// @Param tree query bool false "Return as nested tree (default false)"
// @Success 200 {array} AlbumJSON
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums [get]
func (r *router) listAlbums(c *gin.Context) *serverutil.Response {
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	// Each account's Favorites album is created the first time it lists its
	// albums. A failure only leaves it out of this listing.
	if _, err := favoritesutil.EnsureFavoritesAlbum(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID); err != nil {
		_ = c.Error(err)
	}
	albums, err := r.deps.Database.Queries.ListAlbums(context.Background(), access.Principal().UserID)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result := make([]AlbumJSON, 0, len(albums))
	for _, a := range albums {
		result = append(result, toAlbumJSON(a, r.countItems(c, access, view, a)))
	}

	wantTree := c.Query("tree") == "true"
	if wantTree {
		return serverutil.Ok().WithData(buildTree(result))
	}
	return serverutil.Ok().WithData(result)
}

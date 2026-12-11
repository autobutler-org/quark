package v0_albums

import (
	"context"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/favoritesutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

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

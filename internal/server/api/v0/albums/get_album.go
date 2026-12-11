package v0_albums

import (
	"context"
	"database/sql"
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	album, err := r.deps.Database.Queries.GetAlbum(context.Background(), db.GetAlbumParams{ID: id, UserID: access.Principal().UserID})
	if errors.Is(err, sql.ErrNoRows) {
		return serverutil.NotFound(errAlbumNotFound)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	children, _ := r.deps.Database.Queries.ListChildAlbums(context.Background(), sql.NullInt64{Int64: album.ID, Valid: true})
	result := toAlbumJSON(album, r.countItems(c, access, view, album))
	result.Children = make([]AlbumJSON, 0, len(children))
	for _, ch := range children {
		result.Children = append(result.Children, toAlbumJSON(ch, r.countItems(c, access, view, ch)))
	}
	return serverutil.Ok().WithData(result)
}

package v0_music

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listArtists(c *gin.Context) *serverutil.Response {
	offset, limit, err := paging(c)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	access, resp := v0.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := musicutil.ListArtists(musicutil.ListArtistsParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Offset: offset,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(ArtistsResponse{Artists: result.Artists, Total: result.Total})
}

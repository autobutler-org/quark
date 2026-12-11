package v0_music

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listArtists godoc
// @Summary List music artists
// @Description Returns a page of album artists by name, and how many there are, counted over the tracks the caller can read.
// @Tags music
// @Produce json
// @Param offset query int false "Artists to skip"
// @Param limit query int false "Page size: 50 when absent, at most 200"
// @Success 200 {object} ArtistsResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /music/artists [get]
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

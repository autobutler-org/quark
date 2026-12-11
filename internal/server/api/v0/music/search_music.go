package v0_music

import (
	"errors"
	"strings"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// searchMusic godoc
// @Summary Search the music library
// @Description Matches the query against title, artist, album artist, album and genre, best ranked first, and returns only tracks the caller can read. The snippet is tag text with the matched terms in <b>…</b>; escape it before rendering it as HTML.
// @Tags music
// @Produce json
// @Param q query string true "Search text; FTS5 column filters such as artist:nina pass through"
// @Param limit query int false "Most results: 50 when absent, at most 200"
// @Success 200 {object} SearchResponse
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /music/search [get]
func (r *router) searchMusic(c *gin.Context) *serverutil.Response {
	query := c.Query("q")
	if strings.TrimSpace(query) == "" {
		return serverutil.BadRequest(errors.New("q is required"))
	}
	limit, err := queryInt(c, "limit")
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
	result, err := musicutil.Search(musicutil.SearchParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Access: access,
		Query:  query,
		Limit:  limit,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(SearchResponse{Results: result.Results})
}

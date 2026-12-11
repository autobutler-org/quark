package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setAlbumRules(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var rules collectionutil.Rules
	if err := c.ShouldBindJSON(&rules); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	result, err := collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  v0.OptionalCallerID(c),
		AlbumID: id,
		Rules:   rules,
	})
	if err != nil {
		return albumWriteError(err)
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

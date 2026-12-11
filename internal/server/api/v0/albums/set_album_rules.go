package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// setAlbumRules godoc
// @Summary Replace a collection's rules
// @Description Replaces the rules of one of the caller's rule-based collections (#3570). The collection's photos follow the new rules the next time it is listed; no file is copied or moved.
// @Tags albums
// @Accept json
// @Produce json
// @Param id path int true "Album ID"
// @Param body body collectionutil.Rules true "The collection's rules"
// @Success 200 {object} AlbumJSON
// @Failure 400 {object} serverutil.Response "Bad Request: rules that cannot be read"
// @Failure 404 {object} serverutil.Response "Not Found: no collection of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/rules [put]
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
		return collectionError(err)
	}
	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(toAlbumJSON(result.Album, r.countItems(c, access, view, result.Album)))
}

package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/collectionutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func setAlbumRules(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var rules collectionutil.Rules
	if err := c.ShouldBindJSON(&rules); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}

	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}

	result, err := collectionutil.SetRules(collectionutil.SetRulesParams{
		Ctx:     c.Request.Context(),
		Queries: deps.Database().Queries,
		UserID:  callerID(c),
		AlbumID: id,
		Rules:   rules,
	})
	if err != nil {
		return collectionError(err)
	}
	access, view, err := callerAccess(c, deps)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).
		WithData(toAlbumJSON(result.Album, countItems(c, deps, access, view, result.Album)))
}

var setAlbumRulesRoute = serverutil.ApiRoute(
	"PUT", "/albums/:id/rules", setAlbumRules,
)

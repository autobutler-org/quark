package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// removeAlbumAutoAdd godoc
// @Summary Remove an album's auto-add rule
// @Description Removes the auto-add rule from one of the caller's albums (#3568). Every photo it added stays in the album. Removing a rule the album does not have changes nothing.
// @Tags albums
// @Produce json
// @Param id path int true "Album ID"
// @Success 200 {object} AlbumJSON
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 404 {object} serverutil.Response "Not Found: no ordinary album of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/auto-add [delete]
func removeAlbumAutoAdd(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	return writeAutoAdd(c, id, nil, false)
}

var removeAlbumAutoAddRoute = serverutil.ApiRoute(
	"DELETE", "/albums/:id/auto-add", removeAlbumAutoAdd,
)

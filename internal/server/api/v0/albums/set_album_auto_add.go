package v0_albums

import (
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// setAlbumAutoAdd godoc
// @Summary Set an album's auto-add rule
// @Description Gives one of the caller's ordinary albums an auto-add rule (#3568), replaces it, or pauses it. Photos taken in the date range, in one of the folders, and carrying one of the caller's own tags named in tags (matched ignoring case; another account's tags never match), the parts that are set, are put in the album as items marked autoAdded, now and as they arrive, when the caller can open them and keeps them in their library. No file is copied or moved, nothing is read from what a picture shows, a photo whose tag is later taken off stays, and a photo taken out of the album is not put back.
// @Tags albums
// @Accept json
// @Produce json
// @Param id path int true "Album ID"
// @Param body body setAutoAddRequest true "The rule, and whether it is paused"
// @Success 200 {object} AlbumJSON
// @Failure 400 {object} serverutil.Response "Bad Request: a rule that cannot be read"
// @Failure 404 {object} serverutil.Response "Not Found: no ordinary album of the caller's has that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /albums/{id}/auto-add [put]
func setAlbumAutoAdd(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req setAutoAddRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	return writeAutoAdd(c, id, &req.Rule, req.Paused)
}

var setAlbumAutoAddRoute = serverutil.ApiRoute(
	"PUT", "/albums/:id/auto-add", setAlbumAutoAdd,
)

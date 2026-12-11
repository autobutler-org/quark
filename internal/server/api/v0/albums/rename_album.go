package v0_albums

import (
	"errors"
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/albumutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) renameAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	var req renameAlbumRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("name is required"))
	}

	userID := v0.OptionalCallerID(c)
	if resp := rejectSystemAlbum(c.Request.Context(), r.deps.Database.Queries, userID, id); resp != nil {
		return resp
	}

	result, err := albumutil.RenameAlbum(c.Request.Context(), albumutil.RenameAlbumParams{
		Queries: r.deps.Database.Queries,
		UserID:  userID,
		ID:      id,
		Name:    req.Name,
	})
	if err != nil {
		return albumWriteError(err)
	}

	access, view, resp := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	count := r.countItems(c, access, view, result.Album)

	return serverutil.Ok().WithData(toAlbumJSON(result.Album, count))
}

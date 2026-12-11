package v0_albums

import (
	"context"
	"errors"
	"strconv"

	"github.com/autobutler-org/quark/internal/db"
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) deleteAlbum(c *gin.Context) *serverutil.Response {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}

	userID := v0.OptionalCallerID(c)
	if resp := rejectSystemAlbum(c.Request.Context(), r.deps.Database.Queries, userID, id); resp != nil {
		return resp
	}

	if err := r.deps.Database.Queries.DeleteAlbum(context.Background(), db.DeleteAlbumParams{ID: id, UserID: userID}); err != nil {
		return serverutil.InternalServerError(err)
	}

	return serverutil.Ok().WithStatusCode(204)
}

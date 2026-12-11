package v0_feeds

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) updateFeed(c *gin.Context) *serverutil.Response {
	if failed := v0.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := feedID(c)
	if failed != nil {
		return failed
	}
	var body updateRequest
	if failed := bindBody(c, &body); failed != nil {
		return failed
	}
	result, err := feedutil.Update(feedutil.UpdateParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
		Name:    body.Name,
		Folder:  body.Folder,
	})
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, result.Feed.ID)
	return serverutil.Ok().WithData(result.Feed)
}

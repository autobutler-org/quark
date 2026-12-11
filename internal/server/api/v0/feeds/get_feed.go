package v0_feeds

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getFeed(c *gin.Context) *serverutil.Response {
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
	result, err := feedutil.Get(feedutil.GetParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result.Feed)
}

package v0_feeds

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) deleteFeed(c *gin.Context) *serverutil.Response {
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
	if _, err := feedutil.Delete(feedutil.DeleteParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		ID:      id,
	}); err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, id)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

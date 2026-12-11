package v0_feeds

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listFeeds godoc
// @Summary List the caller's feed subscriptions
// @Description Returns the caller's subscriptions, folders first, then by the caller's name or the publisher's title. Another account's subscriptions are not included. An account with none gets an empty list.
// @Tags feeds
// @Produce json
// @Success 200 {array} feedutil.Feed
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /feeds [get]
func (r *router) listFeeds(c *gin.Context) *serverutil.Response {
	if failed := v0.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	result, err := feedutil.List(feedutil.ListParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
	})
	if err != nil {
		return feedError(err)
	}
	return serverutil.Ok().WithData(result.Feeds)
}

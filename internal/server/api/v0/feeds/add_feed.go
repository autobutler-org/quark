package v0_feeds

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/feedutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) addFeed(c *gin.Context) *serverutil.Response {
	if failed := v0.RequireDatabase(r.deps.Database); failed != nil {
		return failed
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	var body addRequest
	if failed := bindBody(c, &body); failed != nil {
		return failed
	}
	result, err := feedutil.Add(feedutil.AddParams{
		Ctx:      c.Request.Context(),
		Queries:  r.deps.Database.Queries,
		UserID:   principal.UserID,
		URL:      body.URL,
		Name:     body.Name,
		Folder:   body.Folder,
		Discover: body.Discover,
	})
	if errors.Is(err, feedutil.ErrSeveralFeeds) {
		return serverutil.NewResponse().WithStatusCode(http.StatusConflict).WithData(ChoiceJSON{
			Error:      feedutil.ErrSeveralFeeds.Error(),
			Candidates: result.Candidates,
		})
	}
	if err != nil {
		return feedError(err)
	}
	r.publish(principal.UserID, result.Feed.ID)
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result.Feed)
}

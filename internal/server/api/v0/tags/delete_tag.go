// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) deleteTag(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	id, failed := tagID(c)
	if failed != nil {
		return failed
	}
	if _, err := phototagutil.DeleteTag(phototagutil.DeleteTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

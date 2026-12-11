// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) createTag(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	var req tagNameRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	result, err := phototagutil.CreateTag(phototagutil.CreateTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toTagJSON(result.Tag))
}

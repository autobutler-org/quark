// cspell:ignore phototagutil

package v0_tags

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) renameTag(c *gin.Context) *serverutil.Response {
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
	var req tagNameRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	result, err := phototagutil.RenameTag(phototagutil.RenameTagParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
		UserID:   principal.UserID,
		ID:       id,
		Name:     req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithData(toTagJSON(result.Tag))
}

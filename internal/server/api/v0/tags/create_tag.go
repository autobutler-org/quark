// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// createTag godoc
// @Summary Create a photo tag
// @Description Creates one of the caller's tags. The name is trimmed and must be 1 to 64 characters with no control characters. A name the caller already has, ignoring case, is a 409, as is a caller already at 1,000 tags. Publishes photo_tags_changed to the caller's sessions.
// @Tags photo-tags
// @Accept json
// @Produce json
// @Param body body tagNameRequest true "Tag name"
// @Success 201 {object} tagJSON
// @Failure 400 {object} serverutil.Response "the name is not valid"
// @Failure 401 {object} serverutil.Response
// @Failure 409 {object} serverutil.Response "the caller already has a tag with that name, or has too many tags"
// @Failure 413 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags [post]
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
		return tagError(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toTagJSON(result.Tag))
}

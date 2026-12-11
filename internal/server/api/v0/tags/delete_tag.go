// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// deleteTag godoc
// @Summary Delete a photo tag
// @Description Deletes one of the caller's tags and takes it off every photo; the photos themselves are untouched. Another account's id, or one that names nothing, is a 404, for an admin too, and deletes nothing. Publishes photo_tags_changed to the caller's sessions.
// @Tags photo-tags
// @Param id path int true "Tag id"
// @Success 204
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "the caller has no tag with that id"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags/{id} [delete]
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
		return tagError(err)
	}
	r.publish(principal.UserID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

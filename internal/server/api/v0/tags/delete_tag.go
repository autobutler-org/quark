// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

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
func deleteTag(c *gin.Context) *serverutil.Response {
	deps, userID, failed := callerContext(c)
	if failed != nil {
		return failed
	}
	id, failed := tagID(c)
	if failed != nil {
		return failed
	}
	if _, err := phototagutil.DeleteTag(phototagutil.DeleteTagParams{
		Ctx:      c.Request.Context(),
		Database: deps.Database(),
		UserID:   userID,
		ID:       id,
	}); err != nil {
		return tagError(err)
	}
	publish(deps, userID)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

var deleteTagRoute = serverutil.ApiRoute("DELETE", "/photos/tags/:id", deleteTag)

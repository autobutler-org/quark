// cspell:ignore phototagutil

package v0_tags

import (
	"net/http"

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
func createTag(c *gin.Context) *serverutil.Response {
	deps, userID, failed := callerContext(c)
	if failed != nil {
		return failed
	}
	var req tagNameRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	result, err := phototagutil.CreateTag(phototagutil.CreateTagParams{
		Ctx:      c.Request.Context(),
		Database: deps.Database(),
		UserID:   userID,
		Name:     req.Name,
	})
	if err != nil {
		return tagError(err)
	}
	publish(deps, userID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toTagJSON(result.Tag))
}

var createTagRoute = serverutil.ApiRoute("POST", "/photos/tags", createTag)

// cspell:ignore phototagutil

package v0_tags

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// renameTag godoc
// @Summary Rename a photo tag
// @Description Renames one of the caller's tags in place; the photos carrying it keep it. Changing only the case of the name is allowed. Renaming onto another of the caller's tags is a 409, never a merge. Another account's id, or one that names nothing, is a 404, for an admin too. Publishes photo_tags_changed to the caller's sessions.
// @Tags photo-tags
// @Accept json
// @Produce json
// @Param id path int true "Tag id"
// @Param body body tagNameRequest true "New name"
// @Success 200 {object} tagJSON
// @Failure 400 {object} serverutil.Response "the name is not valid"
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "the caller has no tag with that id"
// @Failure 409 {object} serverutil.Response "the caller already has a tag with that name"
// @Failure 413 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags/{id} [patch]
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
		return tagError(err)
	}
	r.publish(principal.UserID)
	return serverutil.Ok().WithData(toTagJSON(result.Tag))
}

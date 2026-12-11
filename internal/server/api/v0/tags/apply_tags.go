// cspell:ignore phototagutil

package v0_tags

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// applyTags godoc
// @Summary Add and remove photo tags on photos
// @Description Adds the caller's tags named in add and removes the caller's tags whose ids are in remove, on every photo in photos (at most 1,000), in one transaction: either every change lands or none does. A name in add the caller does not have yet becomes a new tag. Removals apply before additions. A photo the caller cannot read, or one in their locked private collection, is skipped and counted. An id in remove that is not the caller's is a 404 and changes nothing. The photo files are never modified. Publishes photo_tags_changed to the caller's sessions.
// @Tags photo-tags
// @Accept json
// @Produce json
// @Param body body applyTagsRequest true "Photos and the tags to add and remove"
// @Success 200 {object} applyTagsResponse
// @Failure 400 {object} serverutil.Response "a name is not valid, or too many photos"
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "an id in remove is not one of the caller's tags"
// @Failure 409 {object} serverutil.Response "the caller would pass 1,000 tags"
// @Failure 413 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags/apply [post]
func (r *router) applyTags(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	var req applyTagsRequest
	if failed := bindBody(c, &req); failed != nil {
		return failed
	}
	access, view, failed := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	photos := make([]phototagutil.Photo, 0, len(req.Photos))
	for _, photo := range req.Photos {
		photos = append(photos, phototagutil.Photo{DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath})
	}
	result, err := phototagutil.ApplyTags(phototagutil.ApplyTagsParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Photos:     photos,
		Add:        req.Add,
		Remove:     req.Remove,
	})
	if err != nil {
		return tagError(err)
	}
	r.publish(principal.UserID)
	response := applyTagsResponse{Tagged: result.Updated, Skipped: result.Skipped, Tags: make([]tagJSON, 0, len(result.Added))}
	for _, tag := range result.Added {
		response.Tags = append(response.Tags, toTagJSON(tag))
	}
	return serverutil.Ok().WithData(response)
}

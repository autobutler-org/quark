// cspell:ignore phototagutil

package v0_tags

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listPhotoTags godoc
// @Summary List every account's tags on one photo
// @Description Returns every account's tags on a photo the caller can read, ordered by name ignoring case, each with its owner's username and whether the caller owns it. Only the owner may rename, remove or apply a tag; the others are read-only here. A photo the caller cannot read, or one in their locked private collection, is a 404, the same as one that does not exist.
// @Tags photo-tags
// @Produce json
// @Param serial query string false "Device serial; empty for the internal drive"
// @Param relPath query string true "Photo path on the device"
// @Success 200 {array} photoTagJSON
// @Failure 400 {object} serverutil.Response "relPath is missing"
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "the caller cannot read the photo"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /photos/tags/photo [get]
func (r *router) listPhotoTags(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := v0.Principal(c)
	if resp != nil {
		return resp
	}
	relPath := c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}
	access, view, failed := v0.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if failed != nil {
		return failed
	}
	result, err := phototagutil.TagsOnPhoto(phototagutil.TagsOnPhotoParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		Photo:      phototagutil.Photo{DeviceSerial: c.Query("serial"), RelPath: relPath},
	})
	if err != nil {
		return tagError(err)
	}
	tags := make([]photoTagJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, photoTagJSON{ID: tag.ID, Name: tag.Name, Owner: tag.Username, Mine: tag.Owned})
	}
	return serverutil.Ok().WithData(tags)
}

// cspell:ignore phototagutil

package v0_tags

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/phototagutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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
		return serverutil.ErrorResponse(err)
	}
	tags := make([]photoTagJSON, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tags = append(tags, photoTagJSON{ID: tag.ID, Name: tag.Name, Owner: tag.Username, Mine: tag.Owned})
	}
	return serverutil.Ok().WithData(tags)
}

package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) renamePhotoPreset(c *gin.Context) *serverutil.Response {
	var req renamePhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := r.presetOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.Rename(photopresetutil.RenameParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		ID: c.Param("id"), Name: req.Name,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Preset)
}

package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) createPhotoPreset(c *gin.Context) *serverutil.Response {
	var req createPhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := r.presetOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.Create(photopresetutil.CreateParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		Name: req.Name, Adjustments: req.Adjustments,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(201).WithData(result.Preset)
}

package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listPhotoPresets(c *gin.Context) *serverutil.Response {
	files, username, refused := r.presetOwner(c)
	if refused != nil {
		return refused
	}
	result, err := r.deps.PhotoPresets.List(photopresetutil.ListParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(listPhotoPresetsResponse{Presets: result.Presets})
}

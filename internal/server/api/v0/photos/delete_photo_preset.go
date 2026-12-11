package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) deletePhotoPreset(c *gin.Context) *serverutil.Response {
	files, username, refused := r.presetOwner(c)
	if refused != nil {
		return refused
	}
	if _, err := r.deps.PhotoPresets.Delete(photopresetutil.DeleteParams{
		Ctx: c.Request.Context(), Files: files, Username: username, ID: c.Param("id"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

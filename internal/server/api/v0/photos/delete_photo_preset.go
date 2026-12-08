package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// deletePhotoPreset godoc
// @Summary Delete one of the caller's photo edit presets
// @Description Removes the preset (#4205). Photos it was applied to keep their edit: a saved edit is a rendered file, not a reference to the preset.
// @Tags photos
// @Produce json
// @Param id path string true "Preset ID"
// @Success 204 {object} serverutil.Response "No Content"
// @Failure 403 {object} serverutil.Response "Forbidden: no signed-in account"
// @Failure 404 {object} serverutil.Response "The caller has no preset with that id"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/presets/{id} [delete]
func deletePhotoPreset(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	files, username, refused := presetOwner(c, deps)
	if refused != nil {
		return refused
	}
	if _, err := deps.PhotoPresets().Delete(photopresetutil.DeleteParams{
		Ctx: c.Request.Context(), Files: files, Username: username, ID: c.Param("id"),
	}); err != nil {
		return presetError(err)
	}
	return serverutil.Ok().WithStatusCode(204)
}

var deletePhotoPresetRoute = serverutil.ApiRoute("DELETE", "/photos/presets/:id", deletePhotoPreset)

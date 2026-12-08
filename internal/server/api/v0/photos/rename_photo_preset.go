package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// renamePhotoPreset godoc
// @Summary Rename one of the caller's photo edit presets
// @Description Gives the preset a name of 1 to 64 characters that none of the caller's other presets has, ignoring case (#4205). Its adjustments stay as they are.
// @Tags photos
// @Accept json
// @Produce json
// @Param id path string true "Preset ID"
// @Param body body renamePhotoPresetRequest true "The new name"
// @Success 200 {object} photopresetutil.Preset
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: no signed-in account"
// @Failure 404 {object} serverutil.Response "The caller has no preset with that id"
// @Failure 409 {object} serverutil.Response "Another preset has the name"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/presets/{id} [patch]
func renamePhotoPreset(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req renamePhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := presetOwner(c, deps)
	if refused != nil {
		return refused
	}
	result, err := deps.PhotoPresets().Rename(photopresetutil.RenameParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		ID: c.Param("id"), Name: req.Name,
	})
	if err != nil {
		return presetError(err)
	}
	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(result.Preset)
}

var renamePhotoPresetRoute = serverutil.ApiRoute("PATCH", "/photos/presets/:id", renamePhotoPreset)

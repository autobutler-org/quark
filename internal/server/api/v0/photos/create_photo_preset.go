package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// createPhotoPreset godoc
// @Summary Save the editor's adjustments as a named preset
// @Description Saves light and color adjustments, each from -1 to 1, with any levels and curves (#4536), under a name of 1 to 64 characters that none of the caller's other presets has, ignoring case (#4205). Adjustments that are all 0 are 400. An account keeps at most 200 presets.
// @Tags photos
// @Accept json
// @Produce json
// @Param body body createPhotoPresetRequest true "The name and the adjustments"
// @Success 201 {object} photopresetutil.Preset
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 403 {object} serverutil.Response "Forbidden: no signed-in account"
// @Failure 409 {object} serverutil.Response "Another of the caller's presets has the name"
// @Failure 422 {object} serverutil.Response "The account already has 200 presets"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/presets [post]
func createPhotoPreset(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	var req createPhotoPresetRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	files, username, refused := presetOwner(c, deps)
	if refused != nil {
		return refused
	}
	result, err := deps.PhotoPresets().Create(photopresetutil.CreateParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
		Name: req.Name, Adjustments: req.Adjustments,
	})
	if err != nil {
		return presetError(err)
	}
	return serverutil.Ok().
		WithStatusCode(201).
		WithContentType(serverutil.ContentTypeJSON).
		WithData(result.Preset)
}

var createPhotoPresetRoute = serverutil.ApiRoute("POST", "/photos/presets", createPhotoPreset)

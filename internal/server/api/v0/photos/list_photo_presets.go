package v0_photos

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listPhotoPresets godoc
// @Summary List the caller's photo edit presets
// @Description A preset is a name and a set of light and color adjustments the caller saved from the editor (#4205). They are kept in a hidden file in the caller's home, so every client of the account sees the same ones and no other account sees them. Oldest first.
// @Tags photos
// @Produce json
// @Success 200 {object} listPhotoPresetsResponse
// @Failure 403 {object} serverutil.Response "Forbidden: no signed-in account"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/presets [get]
func listPhotoPresets(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok {
		return serverutil.InternalServerError(nil)
	}
	files, username, refused := presetOwner(c, deps)
	if refused != nil {
		return refused
	}
	result, err := deps.PhotoPresets().List(photopresetutil.ListParams{
		Ctx: c.Request.Context(), Files: files, Username: username,
	})
	if err != nil {
		return presetError(err)
	}
	return serverutil.Ok().
		WithContentType(serverutil.ContentTypeJSON).
		WithData(listPhotoPresetsResponse{Presets: result.Presets})
}

var listPhotoPresetsRoute = serverutil.ApiRoute("GET", "/photos/presets", listPhotoPresets)

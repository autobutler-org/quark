package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// getPhotoMap godoc
// @Summary Get your photo map
// @Description Returns the photo map the caller gets (#4277): their own choices from PUT /settings/me (photoMapEnabled, photoMapTiles, photoMapCustomTileUrl) with the Quark's defaults applied. enabled is the account's own on/off, or the admin default when it never chose. tiles is quark (the Quark's own tile pack), openStreetMap or custom; it is quark when the account never chose, when it chose openStreetMap and an admin has not allowed OpenStreetMap, and when it chose custom with no customTileUrl. defaults is what an admin set: enabled, the on/off an account that never chose follows, and openStreetMapAllowed, whether OpenStreetMap may be offered at all.
// @Tags settings
// @Produce json
// @Success 200 {object} usersettingsutil.ResolvePhotoMapResult
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /settings/photo-map [get]
func getPhotoMap(c *gin.Context) *serverutil.Response {
	userID, err := callerID(c)
	if err != nil {
		return serverutil.Unauthorized(err)
	}
	queries, err := callerQueries(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := usersettingsutil.ResolvePhotoMap(usersettingsutil.ResolvePhotoMapParams{
		Ctx:     c.Request.Context(),
		Queries: queries,
		UserID:  userID,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result)
}

var getPhotoMapRoute = serverutil.ApiRoute("GET", "/settings/photo-map", getPhotoMap)

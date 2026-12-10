package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// getMySettings godoc
// @Summary Get your own settings
// @Description Returns the settings the caller chose for their own account. themeColor overrides the Quark's theme color; the empty string, which is also what an account that has chosen nothing gets, means follow the Quark. disabledNotifications lists the notification types the caller turned off, and is left out when every type is on. themeMode (system, light or dark), refreshIntervalSeconds (0, auto-refresh off, through 3600), documentAutoSave, documentDarkPage and photoDownloadFormat (original or compatible, what downloading a HEIC photo saves) are each left out when the account never chose one, and the app then keeps its own. removeDownloadLocation (on when left out) and removeDownloadCamera (off when left out) say what a photo the caller downloads loses. photoFolders, left out until the account chooses, is the folders that feed its Photos: mode exclude (the default) lists everything but folders, include only what is in them; each folder is a device serial (empty for the internal drive) and a path, and covers its subfolders. photoMapEnabled, photoMapTiles (quark, openStreetMap or custom) and photoMapCustomTileUrl are the caller's photo map choices, each left out until the account chooses; GET /settings/photo-map applies the Quark's defaults to them. A new account starts with a copy of the settings of the admin who created or approved it.
// @Tags settings
// @Produce json
// @Success 200 {object} usersettingsutil.Settings
// @Failure 401 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /settings/me [get]
func getMySettings(c *gin.Context) *serverutil.Response {
	userID, err := callerID(c)
	if err != nil {
		return serverutil.Unauthorized(err)
	}
	queries, err := callerQueries(c)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	result, err := usersettingsutil.Load(c.Request.Context(), usersettingsutil.LoadParams{Queries: queries, UserID: userID})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Settings)
}

var getMySettingsRoute = serverutil.ApiRoute("GET", "/settings/me", getMySettings)

package v0_settings

import (
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

// updatePhotoMapDefaults godoc
// @Summary Set the photo map's defaults
// @Description Sets the photo map's defaults for the whole Quark (#4277). enabled is whether an account that never chose shows its photos on a map; an account's own choice wins. openStreetMapAllowed is whether OpenStreetMap's public tile servers may be offered at all; off, an account that chose them gets the Quark's own tiles. Both are on until an admin sets them, and both are required. Admin-only.
// @Tags settings
// @Accept json
// @Produce json
// @Param body body photoMapDefaultsSetting true "The photo map defaults"
// @Success 200 {object} settingsutil.PhotoMapDefaults
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /settings/photo-map [put]
func updatePhotoMapDefaults(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body photoMapDefaultsSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	defaults := settingsutil.PhotoMapDefaults{Enabled: *body.Enabled, OpenStreetMapAllowed: *body.OpenStreetMapAllowed}
	if err := settingsutil.SetPhotoMapDefaults(defaults); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(defaults)
}

var updatePhotoMapDefaultsRoute = serverutil.ApiRoute("PUT", "/settings/photo-map", updatePhotoMapDefaults)

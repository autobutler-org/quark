package v0_settings

import (
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) updatePhotoMapDefaults(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body photoMapDefaultsSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	defaults := settingsutil.PhotoMapDefaults{Enabled: *body.Enabled, OpenStreetMapAllowed: *body.OpenStreetMapAllowed}
	if err := r.deps.Settings.SetPhotoMapDefaults(defaults); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(defaults)
}

package v0_settings

import (
	"errors"
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

func (r *adminRouter) updateThemeColor(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, usersettingsutil.MaxRequestBytes)
	var body themeColorSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	err := r.deps.Settings.SetThemeColor(*body.ThemeColor)
	if errors.Is(err, settingsutil.ErrInvalidThemeColor) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventPublicSettingsChanged})
	}
	return serverutil.Ok().WithData(PublicSettingsResponse{ThemeColor: *body.ThemeColor})
}

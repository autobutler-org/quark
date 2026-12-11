package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getPublicSettings(_ *gin.Context) *serverutil.Response {
	s, err := r.deps.Settings.Load()
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(PublicSettingsResponse{ThemeColor: s.ThemeColor})
}

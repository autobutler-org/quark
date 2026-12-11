package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// listFeatures godoc
// @Summary List the beta feature flags
// @Description Returns an empty list of beta feature flags for client compatibility. Open to any signed-in user.
// @Tags settings
// @Produce json
// @Success 200 {object} ListFeaturesResponse
// @Failure 401 {object} serverutil.Response
// @Security BearerAuth
// @Router /settings/features [get]
func listFeatures(_ *gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(ListFeaturesResponse{Features: []any{}})
}

var listFeaturesRoute = serverutil.ApiRoute("GET", "/settings/features", listFeatures)

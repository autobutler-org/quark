package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listFeatures(_ *gin.Context) *serverutil.Response {
	return serverutil.Ok().WithData(ListFeaturesResponse{Features: []any{}})
}

package v0_settings

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// updateFeature godoc
// @Summary Turn a beta feature flag on or off
// @Description No beta feature flags are registered, so every key answers 404 after request validation. Admin-only.
// @Tags settings
// @Accept json
// @Produce json
// @Param key path string true "Feature flag key"
// @Param body body featureSetting true "Whether the feature is on"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response "Bad Request"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "unknown feature flag"
// @Security BearerAuth
// @Router /settings/features/{key} [put]
func updateFeature(c *gin.Context) *serverutil.Response {
	var body featureSetting
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	return serverutil.NotFound(errors.New("unknown feature flag"))
}

var updateFeatureRoute = serverutil.ApiRoute("PUT", "/settings/features/:key", updateFeature)

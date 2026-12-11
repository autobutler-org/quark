package v0_auth

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getAuthSalt(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	username := c.Query("username")
	if username == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}

	result, err := authutil.GetSalt(c.Request.Context(), r.deps.Database.Queries, authutil.GetSaltParams{
		Username:   username,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(saltResponse{Salt: result.Salt, Legacy: result.Legacy, LegacyRecovery: result.LegacyRecovery})
}

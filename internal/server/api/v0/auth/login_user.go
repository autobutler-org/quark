package v0_auth

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) loginUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req credentialsBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := authutil.Login(c.Request.Context(), r.deps.Database.Queries, authutil.LoginParams{
		Username:   req.Username,
		Password:   req.Password,
		AuthKey:    req.AuthKey,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
		Guard:      r.deps.LoginGuard,
		ClientIP:   ratelimitutil.ExtractIP(c.ClientIP()),
	})
	if locked := lockoutResponse(c, err); locked != nil {
		return locked
	}
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if errors.Is(err, authutil.ErrInvalidAuthKey) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.Unauthorized(err)
	}

	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(loginResponse{
		Token:          result.SessionToken,
		LegacyRecovery: result.LegacyRecovery,
	})
}

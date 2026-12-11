package v0_auth

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setupAuth(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req newAccountBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.Password); err != nil {
		return serverutil.UpgradeRequired(err)
	}

	files, err := authutil.InternalFiles(r.deps.VFSRegistry)
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := authutil.Setup(c.Request.Context(), authutil.SetupParams{
		Database:            r.deps.Database,
		Username:            req.Username,
		AuthKey:             req.AuthKey,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:          r.deps.Settings.AuthSaltSecret,
		Files:               files,
	})
	if err != nil {
		return serverutil.BadRequest(err)
	}

	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(gin.H{"token": result.SessionToken, "message": "Setup complete."})
}

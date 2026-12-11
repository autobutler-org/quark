package v0_auth

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) recoverAccount(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxKeysRequestBytes)
	var req recoverAccountBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := authutil.RefuseRawSecrets(req.NewPassword); err != nil {
		return serverutil.UpgradeRequired(err)
	}
	afterReset, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := authutil.Recover(c.Request.Context(), r.deps.Database, authutil.RecoverParams{
		Username:               req.Username,
		RecoveryPhrase:         req.RecoveryPhrase,
		RecoveryKey:            req.RecoveryKey,
		NewAuthKey:             req.NewAuthKey,
		NewRecoveryKey:         req.NewRecoveryKey,
		NewRecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:             r.deps.Settings.AuthSaltSecret,
		AfterReset:             afterReset,
	})
	if refusal := accountRefusalResponse(err); refusal != nil {
		return refusal
	}
	if err != nil {
		return serverutil.BadRequest(err)
	}

	announce()
	setSessionCookie(c, result.SessionToken)
	return serverutil.Ok().WithData(gin.H{"token": result.SessionToken})
}

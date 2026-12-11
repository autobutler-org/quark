package v0_auth

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) requestAccount(c *gin.Context) *serverutil.Response {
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

	_, err := authutil.RequestAccount(c.Request.Context(), r.deps.Database.Queries, authutil.RequestAccountParams{
		Username:            req.Username,
		AuthKey:             req.AuthKey,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		SaltSecret:          r.deps.Settings.AuthSaltSecret,
		RequestsEnabled:     r.deps.Settings.GetAccessRequestsEnabled(),
	})
	switch {
	case errors.Is(err, authutil.ErrAccessRequestsOff):
		return serverutil.NotFound(err)
	case errors.Is(err, authutil.ErrUsernameTaken):
		return serverutil.Conflict(err)
	case errors.Is(err, authutil.ErrInvalidUsername), errors.Is(err, authutil.ErrReservedUsername),
		errors.Is(err, authutil.ErrInvalidAuthKey),
		errors.Is(err, authutil.ErrInvalidRecoveryKey), errors.Is(err, authutil.ErrInvalidRecoveryPhraseWords):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(gin.H{})
}

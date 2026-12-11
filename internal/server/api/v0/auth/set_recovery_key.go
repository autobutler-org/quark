package v0_auth

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setRecoveryKey(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := v0.CallerID(c)
	username, hasName := ctxutil.Get[string](c, "username")
	if failed != nil || !hasName || username == "" {
		return serverutil.Unauthorized(v0.ErrNotAuthenticated)
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxKeysRequestBytes)
	var req setRecoveryKeyBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	// Checked before anything is written: a stolen session must not be able to
	// swap the recovery credential for one the thief holds.
	_, err := authutil.VerifyPassword(c.Request.Context(), authutil.VerifyPasswordParams{
		Queries:  r.deps.Database.Queries,
		Username: username,
		Password: req.Password,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	afterSet, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	_, err = authutil.SetRecoveryKey(c.Request.Context(), r.deps.Database, authutil.SetRecoveryKeyParams{
		UserID:              userID,
		RecoveryKey:         req.RecoveryKey,
		RecoveryPhraseWords: req.RecoveryPhraseWords,
		AfterSet:            afterSet,
	})
	switch {
	case errors.Is(err, authutil.ErrInvalidRecoveryKey), errors.Is(err, authutil.ErrInvalidRecoveryPhraseWords):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrNoAuthSalt):
		return serverutil.Conflict(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(v0.ErrNotAuthenticated)
	case err != nil:
		return serverutil.InternalServerError(err)
	}

	announce()
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

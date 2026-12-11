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

func (r *router) changePassword(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	userID, failed := v0.CallerID(c)
	if failed != nil {
		return failed
	}

	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxKeysRequestBytes)
	var req changePasswordBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	// Only the shape of the keys is checked here. ChangePassword checks the
	// caller's auth key before it or this step writes anything.
	afterChange, announce, err := r.storeRewrappedKeys(c.Request.Context(), req.ChatKeys, req.VaultKey)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	// Absent under HTTP Basic auth, which has no session to keep.
	sessionID, _ := ctxutil.Get[string](c, "sessionID")
	_, err = authutil.ChangePassword(c.Request.Context(), r.deps.Database, authutil.ChangePasswordParams{
		UserID:         userID,
		CurrentAuthKey: req.Password,
		NewAuthKey:     req.NewAuthKey,
		AfterChange:    afterChange,
		KeepSessionID:  sessionID,
	})
	if resp := passwordRefusal(err); resp != nil {
		return resp
	}
	switch {
	case errors.Is(err, authutil.ErrInvalidAuthKey):
		return serverutil.BadRequest(err)
	case err != nil:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}

	announce()
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

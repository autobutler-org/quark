package v0_photos

import (
	"errors"
	"fmt"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

func (r *router) unlockPrivate(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req unlockPrivateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("password is required"))
	}
	username, _ := ctxutil.Get[string](c, "username")
	sessionID, _ := ctxutil.Get[string](c, "sessionID")

	result, err := visibilityutil.Unlock(visibilityutil.UnlockParams{
		Ctx:       c.Request.Context(),
		Queries:   r.deps.Database.Queries,
		Store:     r.deps.PhotoUnlocks,
		Username:  username,
		UserID:    v0.OptionalCallerID(c),
		SessionID: sessionID,
		Password:  req.Password,
	})
	switch {
	case err == nil:
		return serverutil.Ok().WithData(privateStatus(result.ExpiresAt))
	case errors.Is(err, visibilityutil.ErrNoSession):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(v0.ErrNotAuthenticated)
	default:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}
}

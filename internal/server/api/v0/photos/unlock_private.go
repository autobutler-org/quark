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

// unlockPrivate godoc
// @Summary Open the private photo collection
// @Description Re-checks the caller's password and opens their private collection on this session for 10 minutes (#3499): collection=private lists it, and its photos' thumbnails, metadata and downloads are served to the caller. It opens nothing for any other account or session. The attempt spends from the sign-in rate limit.
// @Tags photos
// @Accept json
// @Produce json
// @Param request body unlockPrivateRequest true "The auth key the app derives from the password, as sign-in sends it"
// @Success 200 {object} privateStatusResponse
// @Failure 400 {object} serverutil.Response "Bad Request, or a request without a session (HTTP Basic)"
// @Failure 403 {object} serverutil.Response "Wrong password"
// @Failure 426 {object} serverutil.Response "A raw password from an app too old to send an auth key"
// @Failure 429 {object} serverutil.Response "Too many attempts"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /photos/private/unlock [post]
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

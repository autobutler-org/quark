package v0_photos

import (
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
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
func unlockPrivate(c *gin.Context) *serverutil.Response {
	deps, ok := ctxutil.Get[deputil.Dependencies](c, "deps")
	if !ok || deps.Database() == nil {
		return serverutil.InternalServerError(nil)
	}
	var req unlockPrivateRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(fmt.Errorf("password is required"))
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	username, _ := ctxutil.Get[string](c, "username")
	sessionID, _ := ctxutil.Get[string](c, "sessionID")

	result, err := visibilityutil.Unlock(visibilityutil.UnlockParams{
		Ctx:       c.Request.Context(),
		Queries:   deps.Database().Queries,
		Store:     deps.PhotoUnlocks(),
		Username:  username,
		UserID:    principal.UserID,
		SessionID: sessionID,
		Password:  req.Password,
	})
	switch {
	case err == nil:
		return serverutil.Ok().WithContentType(serverutil.ContentTypeJSON).WithData(privateStatus(result.ExpiresAt))
	case errors.Is(err, visibilityutil.ErrNoSession):
		return serverutil.BadRequest(err)
	case errors.Is(err, authutil.ErrIncorrectPassword):
		return serverutil.Forbidden(err)
	case errors.Is(err, authutil.ErrUserNotFound):
		return serverutil.Unauthorized(errors.New("not authenticated"))
	default:
		// ErrAppTooOld is a 426 HttpError, whatever status this names.
		return serverutil.InternalServerError(err)
	}
}

var unlockPrivateRoute = serverutil.ApiRoute("POST", "/photos/private/unlock", unlockPrivate)

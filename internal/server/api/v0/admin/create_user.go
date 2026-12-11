package v0_admin

import (
	"net/http"
	"time"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// createUser godoc
// @Summary Add an account
// @Description Creates an active account with authKey: the standard base64 of the 32-byte key the admin's client derived from the password and the salt GET /auth/salt returned for the new username. A body carrying password, the raw password an app from before auth keys sends, is refused with 426 before anything is checked (#2430). The admin never sees a recovery phrase: the account's client gives it one on its first sign-in. The account's home is made under users/ on the internal device, named after the account, and the account owns it. An existing folder of that name under users/ becomes the home, and a top-level folder of that name does not collide. The account starts with a one-time copy of the calling admin's own settings (GET /settings/me), if the admin has any; later changes by either do not reach the other. Admin-only.
// @Tags admin
// @Accept json
// @Produce json
// @Param body body createUserBody true "The account to add"
// @Success 201 {object} userSummary
// @Failure 400 {object} serverutil.Response "invalid username or authKey"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 409 {object} serverutil.Response "that username is taken"
// @Failure 426 {object} serverutil.Response "the body carried a raw password: the app is too old"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/users [post]
func (r *router) createUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	var req createUserBody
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

	result, err := authutil.CreateUser(c.Request.Context(), authutil.CreateUserParams{
		Database:   r.deps.Database,
		Username:   req.Username,
		AuthKey:    req.AuthKey,
		SaltSecret: r.deps.Settings.AuthSaltSecret,
		Files:      files,
	})
	if err != nil {
		return accountErrorResponse(err)
	}
	r.copyCallerSettings(c, result.UserID)

	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventNewFolder, Path: result.FolderPath})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(userSummary{
		ID:        result.UserID,
		Username:  req.Username,
		Status:    authutil.StatusActive,
		CreatedAt: result.CreatedAt.Format(time.RFC3339),
	})
}

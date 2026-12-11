package v0_admin

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// enableUser godoc
// @Summary Turn an account back on
// @Description Lets a disabled account sign in again, with everything it owned when it was turned off. Admin-only.
// @Tags admin
// @Param username path string true "Username to turn back on"
// @Success 200
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no disabled account has that username"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/enable/{username} [put]
func (r *router) enableUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if _, err := authutil.EnableUser(c.Request.Context(), r.deps.Database.Queries, authutil.EnableUserParams{
		Username: c.Param("username"),
	}); err != nil {
		return accountErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

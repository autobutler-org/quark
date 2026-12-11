package v0_admin

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// demoteUser godoc
// @Summary Demote admin to regular user
// @Description Removes admin role from the given username. Refused with 409 while the Quark has at most one active admin. Admin-only.
// @Tags admin
// @Param username path string true "Username to demote"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no account has that username"
// @Failure 409 {object} serverutil.Response "the last active admin"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/demote/{username} [put]
func (r *router) demoteUser(c *gin.Context) *serverutil.Response {
	target := c.Param("username")
	if target == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if err := authutil.DemoteFromAdmin(c.Request.Context(), r.deps.Database, target); err != nil {
		return accountErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

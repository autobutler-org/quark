package v0_admin

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// promoteUser godoc
// @Summary Promote user to admin
// @Description Grants admin role to the given username. Only an active account can be promoted. Admin-only.
// @Tags admin
// @Param username path string true "Username to promote"
// @Success 200 {object} serverutil.Response
// @Failure 400 {object} serverutil.Response
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no active account has that username"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/promote/{username} [put]
func (r *router) promoteUser(c *gin.Context) *serverutil.Response {
	target := c.Param("username")
	if target == "" {
		return serverutil.BadRequest(errors.New("username is required"))
	}
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if err := authutil.PromoteToAdmin(c.Request.Context(), r.deps.Database.Queries, target); err != nil {
		return accountErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

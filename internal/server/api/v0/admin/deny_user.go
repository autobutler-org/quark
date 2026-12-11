package v0_admin

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/requestlogutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// denyUser godoc
// @Summary Deny an account request
// @Description Deletes a pending account request. Its username is free again at once. The denial is added to the account request history. Admin-only.
// @Tags admin
// @Param username path string true "Username of the pending request"
// @Success 200
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no account request has that username"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /admin/deny/{username} [put]
func (r *router) denyUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}

	if _, err := authutil.DenyRequest(c.Request.Context(), r.deps.Database.Queries, authutil.DenyRequestParams{
		Username: c.Param("username"),
	}); err != nil {
		return accountErrorResponse(err)
	}
	r.recordDecision(c, c.Param("username"), requestlogutil.OutcomeDenied)
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

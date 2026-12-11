package v0_admin

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) disableUser(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	actorID, resp := v0.CallerID(c)
	if resp != nil {
		return resp
	}

	if _, err := authutil.DisableUser(c.Request.Context(), authutil.DisableUserParams{
		Database:    r.deps.Database,
		ActorUserID: actorID,
		Username:    c.Param("username"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	}
	return serverutil.Ok()
}

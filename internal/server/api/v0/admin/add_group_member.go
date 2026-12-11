package v0_admin

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/grouputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) addGroupMember(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	groupID, err := idParam(c, "id", grouputil.ErrGroupNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	userID, err := idParam(c, "userId", authutil.ErrUserNotFound)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}

	result, err := grouputil.AddMember(c.Request.Context(), grouputil.AddMemberParams{
		Database: r.deps.Database,
		GroupID:  groupID,
		UserID:   userID,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil && result.Added {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

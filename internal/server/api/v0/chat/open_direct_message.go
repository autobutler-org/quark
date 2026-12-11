package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) openDirectMessage(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	var body openDirectMessageBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrDirectMessageMembers)
	}
	result, err := chatutil.OpenDirectMessage(chatutil.OpenDirectMessageParams{
		Ctx:           c.Request.Context(),
		Database:      r.deps.Database,
		EventBus:      r.deps.EventBus,
		Principal:     principal,
		UserIDs:       body.UserIDs,
		FromChannelID: body.FromChannelID,
	})
	if err != nil {
		return chatError(err)
	}
	status := http.StatusOK
	if result.Created {
		status = http.StatusCreated
	}
	return serverutil.NewResponse().WithStatusCode(status).WithData(result.Channel)
}

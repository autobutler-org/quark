package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) createChannel(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	var body createChannelBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidName)
	}
	result, err := chatutil.CreateChannel(chatutil.CreateChannelParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		Name:      body.Name,
		Topic:     body.Topic,
		Anonymous: body.Anonymous,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(result.Channel)
}

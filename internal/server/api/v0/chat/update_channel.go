package v0_chat

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) updateChannel(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body updateChannelBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidName)
	}
	result, err := chatutil.UpdateChannel(chatutil.UpdateChannelParams{
		Ctx:             c.Request.Context(),
		Database:        r.deps.Database,
		EventBus:        r.deps.EventBus,
		Principal:       principal,
		ChannelID:       id,
		Name:            body.Name,
		Topic:           body.Topic,
		SlowModeSeconds: body.SlowModeSeconds,
		HideHistory:     body.HideHistory,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Channel)
}

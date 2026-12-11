package v0_chat

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) putMyChannelKeys(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body putMyChannelKeysBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidKeys)
	}
	result, err := chatutil.PutChannelKeys(chatutil.PutChannelKeysParams{
		Ctx:           c.Request.Context(),
		Database:      r.deps.Database,
		EventBus:      r.deps.EventBus,
		Principal:     principal,
		ChannelID:     id,
		BoxPublicKey:  body.BoxPublicKey,
		SignPublicKey: body.SignPublicKey,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

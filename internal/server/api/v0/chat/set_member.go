package v0_chat

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setMember(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body setMemberBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	permissions, err := chatutil.ParsePerms(body.Permissions)
	if err != nil {
		return chatError(err)
	}
	result, err := chatutil.SetMember(chatutil.SetMemberParams{
		Ctx:         c.Request.Context(),
		Database:    r.deps.Database,
		EventBus:    r.deps.EventBus,
		Principal:   principal,
		ChannelID:   id,
		UserID:      body.UserID,
		GroupID:     body.GroupID,
		Permissions: permissions,
		DataDir:     storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

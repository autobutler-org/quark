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

// listMembers godoc
// @Summary List a chat channel's members
// @Description Returns a channel's rows, groups first and then accounts, each by name. A group carries the active accounts in it, everyone's being every active account. Each account carries avatarUpdatedAt (Unix milliseconds) when it has a profile picture, the v parameter for /users/{id}/avatar. Each row carries its own permissions. Anyone with a non-empty set on the channel, a delegated manager included, or an admin may list them. In an anonymous channel (#2949) every account carries pseudonymId and alias; to a caller who is neither an admin nor a holder of manage_members those replace the account's id and username, no account carries avatarUpdatedAt, no group carries users, and every active account the rows reach is an account row with its effective set, ordered by alias.
// @Tags chat
// @Produce json
// @Param id path int true "Channel id"
// @Success 200 {object} chatutil.ListMembersResult
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no such channel, or the caller's set on it is empty and they aren't an admin"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id}/members [get]
func (r *router) listMembers(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	result, err := chatutil.ListMembers(chatutil.ListMembersParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		Principal: principal,
		ChannelID: id,
		DataDir:   storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

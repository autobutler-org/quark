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

// removeMember godoc
// @Summary Remove a chat channel member
// @Description Removes one account's or group's row from a channel and returns the channel's members as they now stand, shown by the set the caller holds after the change. Any member may remove their own account's row, which is leaving. Removing anyone else needs manage_members and a target whose effective set is a strict subset of the caller's, unless the caller holds manage_channel; only an admin may remove the channel's creator or skip those rules. everyone can't be removed from general. Publishes chat_channel_changed to everyone who was or now is a member.
// @Tags chat
// @Accept json
// @Produce json
// @Param id path int true "Channel id"
// @Param body body removeMemberBody true "One account or group"
// @Success 200 {object} chatutil.ListMembersResult
// @Failure 400 {object} serverutil.Response "not exactly one account or group, everyone on general, or the last holder of manage_channel while other members remain, when the caller is not an admin"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "removing someone else without manage_members, or someone the caller may not remove"
// @Failure 404 {object} serverutil.Response "no such channel, the caller's set on it is empty and they aren't an admin, or the account or group has no row"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id}/members [delete]
func (r *router) removeMember(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body removeMemberBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(accessutil.ErrGrantTarget)
	}
	result, err := chatutil.RemoveMember(chatutil.RemoveMemberParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		UserID:    body.UserID,
		GroupID:   body.GroupID,
		DataDir:   storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

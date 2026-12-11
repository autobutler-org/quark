package v0_chat

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// updateChannel godoc
// @Summary Rename a chat channel, change its topic, set its slow mode, or hide its history
// @Description Changes a channel's name, topic, slow mode, whether its new members see earlier messages, or any of them; a field left out is unchanged. slowModeSeconds is how long each member waits between two posts there, 0 to 21600, and 0 turns it off; admins and holders of manage_channel or delete_messages are exempt. With hideHistory on, a member who joins from then on is granted only key versions made after they joined, and served only messages sealed under them; everyone already in keeps the whole history. Turning it off makes those members pending for the earlier versions. Needs manage_channel, or an admin; a direct message is refused with 400. The name rules are create's. permissions in the answer is empty for an admin who isn't a member. Publishes chat_channel_changed, and chat_key_needed when members are owed versions.
// @Tags chat
// @Accept json
// @Produce json
// @Param id path int true "Channel id"
// @Param body body updateChannelBody true "The new name, topic, slow mode, history setting, or any of them"
// @Success 200 {object} chatutil.Channel
// @Failure 400 {object} serverutil.Response "an invalid name or topic, a slow mode outside 0 to 21600 seconds, or a direct message"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller lacks manage_channel"
// @Failure 404 {object} serverutil.Response "no such channel, or the caller's set on it is empty and they aren't an admin"
// @Failure 409 {object} serverutil.Response "another channel has that name"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id} [patch]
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

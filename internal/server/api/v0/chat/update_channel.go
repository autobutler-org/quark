package v0_chat

import (
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

// updateChannel godoc
// @Summary Rename a chat channel, change its topic or set its slow mode
// @Description Changes a channel's name, topic, slow mode or any of them; a field left out is unchanged. slowModeSeconds is how long each member waits between two posts there, 0 to 21600, and 0 turns it off; admins and holders of manage_channel or delete_messages are exempt. Needs manage_channel, or an admin. The name rules are create's. permissions in the answer is empty for an admin who isn't a member. Publishes chat_channel_changed.
// @Tags chat
// @Accept json
// @Produce json
// @Param id path int true "Channel id"
// @Param body body updateChannelBody true "The new name, topic, slow mode or any of them"
// @Success 200 {object} chatutil.Channel
// @Failure 400 {object} serverutil.Response "an invalid name or topic, or a slow mode outside 0 to 21600 seconds"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller lacks manage_channel"
// @Failure 404 {object} serverutil.Response "no such channel, or the caller's set on it is empty and they aren't an admin"
// @Failure 409 {object} serverutil.Response "another channel has that name"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id} [patch]
func updateChannel(c *gin.Context) *serverutil.Response {
	deps, principal, failed := requestContext(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	var body updateChannelBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidName)
	}
	result, err := chatutil.UpdateChannel(chatutil.UpdateChannelParams{
		Ctx:       c.Request.Context(),
		Database:  deps.Database(),
		EventBus:  deps.EventBus(),
		Principal: principal,
		ChannelID: id,
		Name:      body.Name,
		Topic:     body.Topic,

		SlowModeSeconds: body.SlowModeSeconds,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Channel)
}

var updateChannelRoute = serverutil.ApiRoute("PATCH", "/chat/channels/:id", updateChannel)

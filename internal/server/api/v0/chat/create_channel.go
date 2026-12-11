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

// createChannel godoc
// @Summary Create a chat channel
// @Description Creates a private channel and gives the caller every permission on it. Any signed-in account may. With anonymous set the channel is anonymous for good (#2949): its members see each other only by per-channel pseudonym and alias, and the result carries the caller's own pseudonym as selfId. The name is trimmed, has 1 to 64 characters and no line breaks or tabs, and is unique ignoring case; the topic has at most 512 characters. Publishes chat_channel_changed.
// @Tags chat
// @Accept json
// @Produce json
// @Param body body createChannelBody true "The name and an optional topic"
// @Success 201 {object} chatutil.Channel
// @Failure 400 {object} serverutil.Response "an invalid name or topic"
// @Failure 401 {object} serverutil.Response
// @Failure 409 {object} serverutil.Response "another channel has that name"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels [post]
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

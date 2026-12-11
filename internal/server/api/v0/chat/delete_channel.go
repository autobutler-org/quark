package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// deleteChannel godoc
// @Summary Delete a chat channel
// @Description Deletes a channel, its members and its attachment files. Needs manage_channel, or an admin, and general can't be deleted. Publishes chat_channel_changed to everyone who had a non-empty set on it.
// @Tags chat
// @Param id path int true "Channel id"
// @Success 204
// @Failure 400 {object} serverutil.Response "the channel is general"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller lacks manage_channel"
// @Failure 404 {object} serverutil.Response "no such channel, or the caller's set on it is empty and they aren't an admin"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id} [delete]
func (r *router) deleteChannel(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, _ := ctxutil.Get[accessutil.Principal](c, "principal")
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	if _, err := chatutil.DeleteChannel(chatutil.DeleteChannelParams{
		Ctx:       c.Request.Context(),
		Database:  r.deps.Database,
		EventBus:  r.deps.EventBus,
		Principal: principal,
		ChannelID: id,
		DataDir:   storageutil.GetDataDir(),
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

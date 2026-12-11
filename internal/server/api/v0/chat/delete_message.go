package v0_chat

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// deleteMessage godoc
// @Summary Delete a chat message
// @Description Wipes the message's ciphertext, deletes the attachment files bound to it, and sets deletedAt, leaving a tombstone so paging stays contiguous, and tells the channel's readers with chat_message_deleted, and with chat_branch_changed when it was a reply in a side conversation. Allowed for the message's author or a holder of delete_messages, either of whom must hold read_messages now; another reader gets 403 and anyone without read_messages 404, delegated managers, demoted authors and admins included.
// @Tags chat
// @Produce json
// @Param id path int true "Message id"
// @Success 200 {object} chatutil.Message
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller neither wrote it nor holds delete_messages"
// @Failure 404 {object} serverutil.Response "no such message, or the caller lacks read_messages in its channel"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/messages/{id} [delete]
func (r *router) deleteMessage(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := messageID(c)
	if failed != nil {
		return failed
	}
	result, err := chatutil.DeleteMessage(chatutil.DeleteMessageParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal, MessageID: id,
		DataDir: storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result.Message)
}

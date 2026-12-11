package v0_chat

import (
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// listMessages godoc
// @Summary Page a chat channel's encrypted messages
// @Description Returns messages oldest first. With after, the page starts after that id (after=0 is the beginning), which is how a client catches up on anything the events socket dropped. Otherwise it ends before before, or at the newest message when before is left out. Deleted messages come back as tombstones with deletedAt and no ciphertext. A side conversation's replies are left out: GET /chat/messages/{id}/replies pages them. A message with at least one reply that is not deleted carries branch, its reply count, when the newest reply was posted, how many replies past the caller's marker there someone else wrote (unreadCount), and whether the caller wrote the message or a live reply (involved). Needs read_messages; anyone else gets 404, delegated managers and admins included.
// @Tags chat
// @Produce json
// @Param id path int true "Channel id"
// @Param before query int false "Page backward from this message id"
// @Param after query int false "Page forward from this message id"
// @Param limit query int false "At most this many, 50 by default, capped at 200"
// @Success 200 {object} chatutil.ListMessagesResult
// @Failure 401 {object} serverutil.Response
// @Failure 404 {object} serverutil.Response "no such channel, or the caller lacks read_messages"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id}/messages [get]
func (r *router) listMessages(c *gin.Context) *serverutil.Response {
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
	after, forward := c.GetQuery("after")
	afterID, _ := strconv.ParseInt(after, 10, 64)
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	limit := v0.ParseLimit(c)
	result, err := chatutil.ListMessages(chatutil.ListMessagesParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
		Before: before, After: afterID, Forward: forward, Limit: limit, DataDir: storageutil.GetDataDir(),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

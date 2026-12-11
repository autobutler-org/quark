package v0_chat

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/gin-gonic/gin"
)

// postMessage godoc
// @Summary Post an encrypted message to a chat channel
// @Description Stores ciphertext, base64, that the caller's client encrypted under the channel key of keyVersion, and sends the stored row to the channel's readers as chat_message_created. The Quark never sees the text. A ciphertext's 24-byte nonce is taken once per channel and key version: repeating your own live post byte for byte returns it with 200 and stores nothing, and any other reuse is 409. clientMessageId, up to 64 bytes, names the send: a retry encrypts again under a fresh nonce, so it carries the same clientMessageId, and one the caller already sent to this channel returns that message with 200 and stores nothing, whatever the ciphertext. attachmentIds, when set, names up to 10 attachments the caller already uploaded to this channel and has not bound to a message. Each id is 64 lowercase hex characters, sent in the clear so the Quark can delete the files with the message; the name, the media type and the key stay in the ciphertext. They are bound to this message in the same transaction. A retry of this clientMessageId or ciphertext still returns the stored message when those ids are already bound to it. More than 10, or an id that is not 64 lowercase hex characters, is 400. An id the caller cannot bind is 404 and the message is not stored. Ciphertext is at most 16 KiB. poll, when set, makes the message a poll whose question and options are in the ciphertext: closesAt, when set, is when it stops taking answers and has to be in the future and at most a year after the post; allowChange lets an account replace its answer; anonymous serves answers without who gave them, to everyone; resultsAfterClose shows answers only to the author until it closes. A poll field of the wrong type, or one the Quark does not know, is refused. rootId, when set, posts the message as a reply in the side conversation of that channel message, which the channel's message list leaves out and GET /chat/messages/{id}/replies pages, and tells the readers the root's new count with chat_branch_changed: a root that does not exist or is in another channel is 404, a root that is itself a reply is 409, and a poll is 400. A deleted root is fine. In a channel with slow mode, a post sooner than slowModeSeconds after the caller's previous one there, replies and deleted messages included, is 429 with Retry-After and stores nothing, unless the caller is exempt: an admin, or a holder of manage_channel or delete_messages. A retry of a stored post is still 200. Needs send_messages, and attach_files when attachmentIds is set; a reader without the one it needs gets 403, and anyone without read_messages 404, delegated managers and admins included.
// @Tags chat
// @Accept json
// @Produce json
// @Param id path int true "Channel id"
// @Param body body postMessageBody true "The encrypted message"
// @Success 201 {object} chatutil.Message
// @Success 200 {object} chatutil.Message "the caller already posted this clientMessageId or exactly this ciphertext; nothing new was stored"
// @Failure 400 {object} serverutil.Response "ciphertext too short, a key version the channel doesn't have, a clientMessageId over 64 bytes, more than 10 attachment ids, an attachment id that is not 64 lowercase hex characters, poll settings of the wrong shape, a closesAt in the past or more than a year ahead, or a poll with a rootId"
// @Failure 401 {object} serverutil.Response
// @Failure 403 {object} serverutil.Response "the caller reads the channel but lacks send_messages, or names attachments without attach_files"
// @Failure 404 {object} serverutil.Response "no such channel, the caller lacks read_messages, an attachment the caller cannot bind to this message, or a rootId naming no message in this channel"
// @Failure 409 {object} serverutil.Response "the channel already has a message with this nonce under keyVersion, deleted ones included, or a rootId naming a message that is itself a reply"
// @Failure 413 {object} serverutil.Response "ciphertext over 16 KiB"
// @Failure 429 {object} serverutil.Response "the caller sent too many of these in a short time, the limit being per account, or slow mode does not let them post yet"
// @Failure 500 {object} serverutil.Response
// @Security BearerAuth
// @Router /chat/channels/{id}/messages [post]
func (r *router) postMessage(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "messages"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxMessageRequestBytes)
	var body postMessageBody
	if err := bindPostMessage(c.Request.Body, &body); err != nil {
		if tooLarge := new(http.MaxBytesError); errors.As(err, &tooLarge) {
			return chatError(chatutil.ErrMessageTooLarge)
		}
		// A poll field that does not decode is its own error. Any other bind
		// failure stays the ciphertext one, which is what a bad message is (#3944).
		if errors.Is(err, chatutil.ErrMalformedPoll) {
			return chatError(err)
		}
		return serverutil.BadRequest(chatutil.ErrInvalidMessage)
	}
	result, err := chatutil.PostMessage(chatutil.PostMessageParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		ChannelID: id, KeyVersion: body.KeyVersion, Ciphertext: body.Ciphertext, ClientMessageID: body.ClientMessageID,
		Poll: body.Poll, AttachmentIDs: body.AttachmentIDs, RootID: body.RootID, DataDir: storageutil.GetDataDir(),
	})
	if slow := new(chatutil.SlowModeError); errors.As(err, &slow) {
		c.Header("Retry-After", retryAfter(slow.NextPostAt))
	}
	if err != nil {
		return chatError(err)
	}
	status := http.StatusCreated
	if result.Repeated {
		status = http.StatusOK
	}
	return serverutil.NewResponse().WithStatusCode(status).WithData(result.Message)
}

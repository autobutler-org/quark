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

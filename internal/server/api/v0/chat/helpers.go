package v0_chat

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log"
	"math"
	"net/http"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// rateLimited is a 429 once the caller has spent its budget for route on
// the chat limiter, and nil otherwise (#2485). Each route has its own bucket.
func (r *router) rateLimited(principal accessutil.Principal, route string) *serverutil.Response {
	if r.deps.ChatRateLimiter.Allow(strconv.FormatInt(principal.UserID, 10) + " " + route) {
		return nil
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(errTooManyRequests)
}

// retryAfter is a Retry-After header's whole seconds until next, at least 1.
func retryAfter(next time.Time) string {
	return strconv.FormatInt(max(1, int64(math.Ceil(time.Until(next).Seconds()))), 10)
}

// bindPostMessage reads a post. The poll object, when set, rejects a field of
// the wrong type or one the Quark does not know, as chatutil.ErrMalformedPoll
// (#3944). The rest of the body keeps the usual decoding: an unknown field
// there is ignored, and any other malformed body is the decoder's error.
func bindPostMessage(r io.Reader, body *postMessageBody) error {
	dec := json.NewDecoder(r)
	var raw struct {
		Ciphertext      []byte          `json:"ciphertext"`
		KeyVersion      int64           `json:"keyVersion"`
		ClientMessageID string          `json:"clientMessageId"`
		AttachmentIDs   []string        `json:"attachmentIds"`
		RootID          int64           `json:"rootId"`
		Poll            json.RawMessage `json:"poll"`
	}
	if err := dec.Decode(&raw); err != nil {
		return err
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		if err == nil {
			return errors.New("more than one JSON value")
		}
		return err
	}
	body.Ciphertext = raw.Ciphertext
	body.KeyVersion = raw.KeyVersion
	body.ClientMessageID = raw.ClientMessageID
	body.AttachmentIDs = raw.AttachmentIDs
	body.RootID = raw.RootID
	pollJSON := bytes.TrimSpace(raw.Poll)
	if len(pollJSON) == 0 || bytes.Equal(pollJSON, []byte("null")) {
		return nil
	}
	pollDec := json.NewDecoder(bytes.NewReader(pollJSON))
	pollDec.DisallowUnknownFields()
	var poll chatutil.PollSettings
	if err := pollDec.Decode(&poll); err != nil {
		return chatutil.ErrMalformedPoll
	}
	body.Poll = &poll
	return nil
}

// channelID reads the :id path parameter. One that isn't a positive integer
// names no channel.
func channelID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(chatutil.ErrChannelNotFound)
	}
	return id, nil
}

// messageID reads the :id path parameter of a message route. One that isn't
// a positive integer names no message.
func messageID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || id <= 0 {
		return 0, serverutil.NotFound(chatutil.ErrMessageNotFound)
	}
	return id, nil
}

// chatError delegates typed domain HTTP errors to serverutil.ErrorResponse.
// Anything else is logged and answered with a generic 500, because its text
// can carry host paths (#4050).
func chatError(err error) *serverutil.Response {
	if serverutil.HTTPStatusOf(err) != 0 {
		return serverutil.ErrorResponse(err)
	}
	log.Printf("[chat] %v", err)
	return serverutil.InternalServerError(errors.New("internal server error"))
}

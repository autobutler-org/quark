package v0_chat

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) regenerateKeyVersion(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	// The same bucket as POST /keys (#2485): regenerating is another way to
	// mint a version, and an admin must not bury the channel under them.
	if limited := r.rateLimited(principal, "keys"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxKeysRequestBytes)
	var body createKeyVersionBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidGrant)
	}
	result, err := chatutil.CreateKeyVersion(chatutil.CreateKeyVersionParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		EventBus:   r.deps.EventBus,
		Principal:  principal,
		ChannelID:  id,
		Version:    body.Version,
		SealedKey:  body.SealedKey,
		Signature:  body.Signature,
		Regenerate: true,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

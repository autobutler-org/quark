package v0_chat

import (
	"log"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) putMyKeys(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxKeysRequestBytes)
	var body chatutil.Keys
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(chatutil.ErrInvalidKeys)
	}
	result, err := chatutil.PutKeys(chatutil.PutKeysParams{
		Ctx:     c.Request.Context(),
		Queries: r.deps.Database.Queries,
		UserID:  principal.UserID,
		Keys:    body,
	})
	if err != nil {
		return chatError(err)
	}
	// Newly published or replaced keys make the caller pending in its
	// channels. Best-effort: clients also check when they open a channel.
	if _, err := chatutil.NotifyKeyNeeded(chatutil.NotifyKeyNeededParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus,
	}); err != nil {
		log.Printf("[chat] key needs after new keys: %v", err)
	}
	return serverutil.Ok().WithData(result.Keys)
}

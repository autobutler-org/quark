package v0_chat

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) markBranchRead(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := v0.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "read"); limited != nil {
		return limited
	}
	id, failed := messageID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, chatutil.MaxMarkReadRequestBytes)
	var body markReadBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(errors.New("a read marker needs a messageId"))
	}
	result, err := chatutil.MarkBranchRead(chatutil.MarkBranchReadParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		RootID: id, MessageID: body.MessageID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

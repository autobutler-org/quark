package v0_chat

import (
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listReplies(c *gin.Context) *serverutil.Response {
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
	after, forward := c.GetQuery("after")
	afterID, _ := strconv.ParseInt(after, 10, 64)
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	limit := v0.ParseLimit(c)
	result, err := chatutil.ListReplies(chatutil.ListRepliesParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, MessageID: id,
		Before: before, After: afterID, Forward: forward, Limit: limit,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

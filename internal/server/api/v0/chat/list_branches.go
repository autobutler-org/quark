package v0_chat

import (
	"strconv"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listBranches(c *gin.Context) *serverutil.Response {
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
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	limit := v0.ParseLimit(c)
	result, err := chatutil.ListBranches(chatutil.ListBranchesParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
		Before: before, Limit: limit,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

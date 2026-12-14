package chat

import (
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// saveMessage answers PUT /chat/messages/:id/saved, which saves the message
// for the caller, and DELETE, which takes it off.
func (r *router) saveMessage(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "saved"); limited != nil {
		return limited
	}
	id, failed := messageID(c)
	if failed != nil {
		return failed
	}
	if err := SaveMessage(SaveMessageParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		MessageID: id, Saved: c.Request.Method == http.MethodPut,
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) listSaved(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	before, _ := strconv.ParseInt(c.Query("before"), 10, 64)
	result, err := ListSaved(ListSavedParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal,
		Before: before, Limit: apiutil.ParseLimit(c),
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

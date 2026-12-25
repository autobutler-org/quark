package chat

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listPins(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	result, err := ListPins(ListPinsParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, Principal: principal, ChannelID: id,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) pinMessage(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "pins"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, MaxPinRequestBytes)
	var body pinMessageBody
	if err := c.ShouldBindJSON(&body); err != nil || body.MessageID <= 0 {
		return serverutil.BadRequest(errors.New("pinning a message needs a positive messageId"))
	}
	result, err := PinMessage(PinMessageParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		ChannelID: id, MessageID: body.MessageID,
	})
	if err != nil {
		return chatError(err)
	}
	return serverutil.Ok().WithData(result)
}

func (r *router) unpinMessage(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, failed := apiutil.Principal(c)
	if failed != nil {
		return failed
	}
	if limited := r.rateLimited(principal, "pins"); limited != nil {
		return limited
	}
	id, failed := channelID(c)
	if failed != nil {
		return failed
	}
	msgID, err := strconv.ParseInt(c.Param("messageId"), 10, 64)
	if err != nil || msgID <= 0 {
		return serverutil.NotFound(ErrMessageNotFound)
	}
	if err := UnpinMessage(UnpinMessageParams{
		Ctx: c.Request.Context(), Database: r.deps.Database, EventBus: r.deps.EventBus, Principal: principal,
		ChannelID: id, MessageID: msgID,
	}); err != nil {
		return chatError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

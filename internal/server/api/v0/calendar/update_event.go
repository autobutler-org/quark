package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) updateEvent(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	var req eventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(bindError(err))
	}
	input, err := toInput(req)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := calendarutil.UpdateEvent(c.Request.Context(), calendarutil.UpdateEventParams{
		Queries: r.deps.Database.Queries,
		ID:      id,
		Input:   input,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	return serverutil.Ok().WithData(toEventJSON(result.Event, v0.OptionalCallerID(c)))
}

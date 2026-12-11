package v0_calendar

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) createEvent(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	var req eventRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(bindError(err))
	}
	input, err := toInput(req)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	caller := v0.OptionalCallerID(c)
	result, err := calendarutil.CreateEvent(c.Request.Context(), calendarutil.CreateEventParams{
		Queries:   r.deps.Database.Queries,
		Input:     input,
		CreatedBy: caller,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(result.Event.ID)
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(toEventJSON(result.Event, caller))
}

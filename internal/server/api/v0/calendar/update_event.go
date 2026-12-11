package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// updateEvent godoc
// @Summary Update a calendar event
// @Description Replaces every field of an event, under the same rules as a create, and tells every open client it changed. For a repeating event the change applies to the whole series. The event keeps its owner.
// @Tags calendar
// @Accept json
// @Produce json
// @Param id path int true "Event ID"
// @Param body body eventRequest true "The event's new fields"
// @Success 200 {object} EventJSON
// @Failure 400 {object} serverutil.Response "Bad Request: a malformed id or body, or an event that breaks a rule"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /calendar/events/{id} [put]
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

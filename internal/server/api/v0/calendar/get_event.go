package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// getEvent godoc
// @Summary Get a calendar event
// @Description Returns one event of the household calendar. A repeating event is returned as its series.
// @Tags calendar
// @Produce json
// @Param id path int true "Event ID"
// @Success 200 {object} EventJSON
// @Failure 400 {object} serverutil.Response "Bad Request: id is not a number"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /calendar/events/{id} [get]
func (r *router) getEvent(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}

	result, err := calendarutil.GetEvent(c.Request.Context(), calendarutil.GetEventParams{
		Queries: r.deps.Database.Queries,
		ID:      id,
	})
	if err != nil {
		return eventError(err)
	}
	return serverutil.Ok().WithData(toEventJSON(result.Event, v0.OptionalCallerID(c)))
}

package v0_calendar

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// deleteEvent godoc
// @Summary Delete a calendar event
// @Description Deletes an event, every occurrence of a repeating one included, and tells every open client it changed.
// @Tags calendar
// @Param id path int true "Event ID"
// @Success 204
// @Failure 400 {object} serverutil.Response "Bad Request: id is not a number"
// @Failure 404 {object} serverutil.Response "Not Found"
// @Failure 500 {object} serverutil.Response "Internal Server Error"
// @Security BearerAuth
// @Router /calendar/events/{id} [delete]
func (r *router) deleteEvent(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}

	if _, err := calendarutil.DeleteEvent(c.Request.Context(), calendarutil.DeleteEventParams{
		Queries: r.deps.Database.Queries,
		ID:      id,
	}); err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

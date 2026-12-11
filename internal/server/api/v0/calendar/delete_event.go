package v0_calendar

import (
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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

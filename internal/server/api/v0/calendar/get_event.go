package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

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

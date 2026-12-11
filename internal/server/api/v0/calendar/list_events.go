package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listEvents(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	from, err := parseInstant("from", c.Query("from"))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	to, err := parseInstant("to", c.Query("to"))
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := calendarutil.ListEvents(c.Request.Context(), calendarutil.ListEventsParams{
		Queries: r.deps.Database.Queries,
		From:    from,
		To:      to,
	})
	if err != nil {
		return eventError(err)
	}

	caller := v0.OptionalCallerID(c)
	events := make([]EventJSON, 0, len(result.Events))
	for _, e := range result.Events {
		events = append(events, toEventJSON(e, caller))
	}
	return serverutil.Ok().WithData(EventListJSON{Events: events})
}

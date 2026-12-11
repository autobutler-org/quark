package v0_calendar

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) moveEvent(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, ok := eventID(c)
	if !ok {
		return serverutil.BadRequest(errBadID)
	}
	var req moveRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("the body must be JSON"))
	}
	occurrence, err := parseInstant("occurrenceStart", req.OccurrenceStart)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	start, err := parseInstant("start", req.Start)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	end, err := parseInstant("end", req.End)
	if err != nil {
		return serverutil.BadRequest(err)
	}

	result, err := calendarutil.MoveEvent(c.Request.Context(), calendarutil.MoveEventParams{
		Database:        r.deps.Database,
		ID:              id,
		Scope:           req.Scope,
		OccurrenceStart: occurrence,
		Start:           start,
		End:             end,
	})
	if err != nil {
		return eventError(err)
	}
	r.publishChanged(id)
	caller := v0.OptionalCallerID(c)
	body := MoveJSON{Series: toEventJSON(result.Series, caller)}
	if result.Created != nil {
		created := toEventJSON(*result.Created, caller)
		body.Created = &created
	}
	return serverutil.Ok().WithData(body)
}

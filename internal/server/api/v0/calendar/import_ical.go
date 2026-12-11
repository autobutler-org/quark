package v0_calendar

import (
	"errors"
	"net/http"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// maxICalBytes bounds an imported .ics file.
const maxICalBytes = 8 << 20

func (r *router) importICal(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	result, err := calendarutil.ImportICal(c.Request.Context(), calendarutil.ImportICalParams{
		Database:  r.deps.Database,
		Reader:    http.MaxBytesReader(c.Writer, c.Request.Body, maxICalBytes),
		CreatedBy: v0.OptionalCallerID(c),
	})
	if _, tooLarge := errors.AsType[*http.MaxBytesError](err); tooLarge {
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(errors.New("the file can be at most 8 MiB"))
	}
	if errors.Is(err, calendarutil.ErrInvalidICal) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	if result.Imported > 0 {
		r.publishChanged(0)
	}
	return serverutil.Ok().WithData(ImportICalJSON{Imported: result.Imported, Skipped: result.Skipped})
}

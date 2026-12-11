package v0_calendar

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/calendarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) exportICal(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	c.Header("Content-Type", "text/calendar; charset=utf-8")
	c.Header("Content-Disposition", `attachment; filename="quark.ics"`)
	_, err := calendarutil.ExportICal(c.Request.Context(), calendarutil.ExportICalParams{
		Queries: r.deps.Database.Queries,
		Writer:  c.Writer,
	})
	if err != nil && !c.Writer.Written() {
		c.Writer.Header().Del("Content-Disposition")
		c.Writer.Header().Del("Content-Type")
		return serverutil.InternalServerError(err)
	}
	// Once the body has begun, an error can only cut it short.
	return nil
}

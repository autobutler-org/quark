package v0_calendar

import (
	"errors"
	"net/url"

	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getICalURL(c *gin.Context) *serverutil.Response {
	token, _ := ctxutil.Get[string](c, "sessionToken")
	if token == "" {
		return serverutil.NotFound(errors.New("a signed-in session is needed for a subscription link"))
	}
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	link := url.URL{Scheme: scheme, Host: c.Request.Host, Path: "/api/v0/calendar/ical", RawQuery: url.Values{"token": {token}}.Encode()}
	return serverutil.Ok().WithData(ICalURLJSON{URL: link.String()})
}

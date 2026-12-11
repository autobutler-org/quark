package v0_hostname

import (
	"fmt"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/hostnameutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) setHostname(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
	var body setHostnameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	result, err := hostnameutil.SetHostname(c.Request.Context(), hostnameutil.SetHostnameParams{
		System:   r.deps.HostnameSystem,
		Hostname: body.Hostname,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventHostnameChanged,
			Data: eventbus.HostnameChanged{Hostname: result.Hostname, AdvertisedHostname: result.AdvertisedHostname},
		})
	}
	return serverutil.Ok().WithData(hostnameResponse{
		Available:          true,
		Hostname:           result.Hostname,
		AdvertisedHostname: result.AdvertisedHostname,
	})
}

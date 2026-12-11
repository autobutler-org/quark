package v0_hostname

import (
	"github.com/autobutler-org/quark/pkg/util/hostnameutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func (r *router) getHostname(c *gin.Context) *serverutil.Response {
	result, err := hostnameutil.GetHostname(c.Request.Context(), hostnameutil.GetHostnameParams{System: r.deps.HostnameSystem})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(hostnameResponse{
		Available:          result.Available,
		Reason:             string(result.Reason),
		Hostname:           result.Hostname,
		AdvertisedHostname: result.AdvertisedHostname,
	})
}

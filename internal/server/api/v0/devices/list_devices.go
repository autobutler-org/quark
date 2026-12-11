package v0_devices

import (
	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) listDevices(c *gin.Context) *serverutil.Response {
	if resp := v0.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	rows, err := r.deps.Database.Queries.ListConnectedDevices(c.Request.Context())
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// The same two values trackDevice keys the row on.
	ip, userAgent := c.ClientIP(), c.Request.UserAgent()
	result := make([]ConnectedDeviceJSON, len(rows))
	for i, d := range rows {
		result[i] = ConnectedDeviceJSON{
			ID:           d.ID,
			IPAddress:    d.IpAddress,
			UserAgent:    d.UserAgent,
			FirstSeenAt:  d.FirstSeenAt,
			LastSeenAt:   d.LastSeenAt,
			RequestCount: d.RequestCount,
			Current:      d.IpAddress == ip && d.UserAgent == userAgent,
		}
	}
	return serverutil.Ok().WithData(result)
}

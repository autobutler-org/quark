// Package system owns host and operational domains: devices, SSE events, health metrics, hostname, background jobs, SSH access, and version/updates.
package system

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"strconv"
	"time"
)

func (r *devicesAdminRouter) deleteDevice(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(err)
	}
	if err := r.deps.Database.Queries.DeleteConnectedDevice(c.Request.Context(), id); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}

// ConnectedDeviceJSON is the API representation of a connected device.
type ConnectedDeviceJSON struct {
	ID           int64     `json:"id"`
	IPAddress    string    `json:"ipAddress"`
	UserAgent    string    `json:"userAgent"`
	FirstSeenAt  time.Time `json:"firstSeenAt"`
	LastSeenAt   time.Time `json:"lastSeenAt"`
	RequestCount int64     `json:"requestCount"`
	// Current is true for the row whose IP address and User-Agent match the
	// request that asked for the list.
	Current bool `json:"current"`
}

// DevicesDeps holds the dependencies required by the /api/v0/devices routers.
type DevicesDeps struct {
	Database *db.DatabaseSqlc
}

func NewDevicesRouter(deps DevicesDeps) serverutil.Router {
	return &devicesRouter{deps: deps}
}

// NewDevicesAdminRouter returns the route that deletes connected-device records.
// Mount it behind middleware.RequireAdmin.
func NewDevicesAdminRouter(deps DevicesDeps) serverutil.Router {
	return &devicesAdminRouter{deps: deps}
}

func (r *devicesRouter) listDevices(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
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

var devicesRouteOps = map[string]serverutil.OperationSpec{
	"GET /devices": {
		Summary:     "List connected devices",
		Description: "Returns the unique client IP + User-Agent combinations that have connected to the quark, most recently seen first, with current set on the one that matches this request. The list is bounded: the least recently seen are dropped past a cap and after a month unseen.",
		Tags:        []string{"devices"},
		Response:    []ConnectedDeviceJSON{},
		Errors:      []int{500},
	},
	"DELETE /devices/{id}": {
		Summary:     "Remove a connected device record",
		Description: "Deletes a connected device entry by ID",
		Tags:        []string{"devices"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Device ID"},
		},
		Errors: []int{400, 500},
	},
}

type devicesRouter struct {
	deps DevicesDeps
}

func (r *devicesRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/devices", r.listDevices),
	}, devicesRouteOps)
}

// devicesAdminRouter holds the route that removes connected-device records.
type devicesAdminRouter struct {
	deps DevicesDeps
}

func (r *devicesAdminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("DELETE", "/devices/:id", r.deleteDevice),
	}, devicesRouteOps)
}

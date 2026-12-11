// Package v0_devices serves /api/v0/devices: the clients that have connected to this Quark. Listing them is open to
// any user; removing a record is admin-only.
package v0_devices

import (
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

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

// Deps holds the dependencies required by the /api/v0/devices routers.
type Deps struct {
	Database *db.DatabaseSqlc
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the route that deletes connected-device records.
// Mount it behind middleware.RequireAdmin.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}

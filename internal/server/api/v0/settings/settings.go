// Package v0_settings serves /api/v0/settings.
//
// Public, no session: GET /settings/public, the Quark's settings that are safe to show on the sign-in page (its
// theme color).
//
// Any signed-in user: reading remote access (GET /settings/remote-access), pairing a device for remote access (POST /settings/remote-access/devices), listing the
// beta feature flags (GET /settings/features), and reading and replacing the caller's own settings (GET and PUT
// /settings/me), which act only on the session's account, and reading the caller's photo map with the Quark's defaults
// applied (GET /settings/photo-map).
//
// Admin-only: the routes that change appliance-wide settings, such as turning remote access on and off, account
// requests (PUT /settings/access-requests), a feature flag (PUT /settings/features/:key), and the Quark's theme
// color (PUT /settings/theme-color), the photo map's defaults (PUT /settings/photo-map), and reading how each device's remote-access traffic travels (GET
// /settings/remote-access/paths).
package v0_settings

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// Deps holds the dependencies required by the settings routers.
type Deps struct {
	Database              *db.DatabaseSqlc
	EventBus              *eventbus.Bus
	PairDeviceRateLimiter *ratelimitutil.Limiter
	Remote                *remoteutil.Manager
	Settings              *settingsutil.Store
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// NewAdminRouter returns the routes that change appliance-wide settings and
// turn remote access on and off. Mount it behind middleware.RequireAdmin: they
// affect every account on the Quark and expose it to the network.
func NewAdminRouter(deps Deps) serverutil.Router {
	return &adminRouter{deps: deps}
}

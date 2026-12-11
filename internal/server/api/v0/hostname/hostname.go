// Package v0_hostname serves the admin-only /api/v0/hostname routes: reading what the device is called and whether
// it can be renamed, and renaming it.
package v0_hostname

import (
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/hostnameutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Deps holds the dependencies used by the hostname router.
type Deps struct {
	EventBus       *eventbus.Bus
	HostnameSystem hostnameutil.System
}

// NewRouter returns the hostname routes. Mount it behind
// middleware.RequireAdmin: a rename moves the device to a new address for
// everyone using it (#2344).
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

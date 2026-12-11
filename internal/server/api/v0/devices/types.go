package v0_devices

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.ApiRoute("GET", "/devices", r.listDevices),
	}
}

// adminRouter holds the route that removes connected-device records.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.ApiRoute("DELETE", "/devices/:id", r.deleteDevice),
	}
}

package v0_devices

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/devices", r.listDevices),
	}, routeOps)
}

// adminRouter holds the route that removes connected-device records.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("DELETE", "/devices/:id", r.deleteDevice),
	}, routeOps)
}

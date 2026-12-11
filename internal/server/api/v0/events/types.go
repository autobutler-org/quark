package v0_events

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.NewRoute("GET", "/events", r.streamEvents, serverutil.WithQueryToken()),
	}, routeOps)
}

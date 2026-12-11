package v0_users

import "github.com/autobutler-org/quark/pkg/util/serverutil"

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("PUT", "/users/me/avatar", r.setAvatar, serverutil.WithQueryToken()),
		serverutil.ApiRoute("DELETE", "/users/me/avatar", r.deleteAvatar, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/users/:id/avatar", r.getAvatar, serverutil.WithQueryToken()),
	}, routeOps)
}

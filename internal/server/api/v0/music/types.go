package v0_music

import "github.com/autobutler-org/quark/pkg/util/serverutil"

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/music/tracks", r.listTracks),
		serverutil.ApiRoute("GET", "/music/albums", r.listAlbums),
		serverutil.ApiRoute("GET", "/music/artists", r.listArtists),
		serverutil.ApiRoute("GET", "/music/genres", r.listGenres),
		serverutil.ApiRoute("GET", "/music/search", r.searchMusic),
		serverutil.ApiRoute("GET", "/music/status", r.getStatus),
	}, routeOps)
}

// adminRouter holds the route that queues a library scan.
type adminRouter struct {
	deps AdminDeps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/music/rescan", r.rescanLibrary),
	}, routeOps)
}

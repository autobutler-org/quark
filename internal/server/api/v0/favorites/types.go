package v0_favorites

import "github.com/autobutler-org/quark/pkg/util/serverutil"

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/photos/favorite", r.toggleFavorite),
		serverutil.ApiRoute("GET", "/photos/favorite", r.isFavorite),
		serverutil.ApiRoute("GET", "/photos/favorites", r.listFavorites),
	}, routeOps)
}

type favoriteRequest struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

type favoriteResponse struct {
	IsFavorite bool `json:"isFavorite"`
}

type favoriteItemJSON struct {
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	CreatedAt    string `json:"createdAt"`
}

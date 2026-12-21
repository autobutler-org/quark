// Package sites publishes folders as websites (#1754). The owner of a folder
// turns it on through /api/v0/sites, and the folder is then served to anyone
// who can reach the Quark, with no sign-in, at /sites/<slug>/.
package sites

import (
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds what the /api/v0/sites router and the public site routes use.
type Deps struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter serves the /api/v0/sites routes, which publish and unpublish.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// Register mounts the published folders at /sites/<slug>/ on the engine,
// outside /api, where no session is required.
func Register(engine *gin.Engine, deps Deps) {
	r := &router{deps: deps}
	engine.GET(sitesPrefix+":slug/*path", r.serveSite)
	engine.HEAD(sitesPrefix+":slug/*path", r.serveSite)
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /sites": {
		Summary:     "Where a folder is published",
		Description: "Returns the address a folder is published at, empty when it is not. Only an owner of the folder or an admin may ask.",
		Tags:        []string{"sites"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty is the internal device"},
			{Name: "relPath", In: "query", Required: true, Description: "Folder on the device"},
		},
		Response: Site{},
		Errors:   []int{400, 401, 403, 404, 500},
	},
	"PUT /sites": {
		Summary:         "Publish a folder as a website",
		Description:     "Serves the folder and everything in it at the returned address, to anyone who can reach this Quark, with no sign-in. Publishing a published folder returns the address it has. Only an owner of the folder or an admin may. A whole device, the users and groups folders, an account's home and a group's folder can't be published.",
		Tags:            []string{"sites"},
		Request:         siteBody{},
		RequestRequired: true,
		RequestDesc:     "The folder",
		Response:        Site{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"DELETE /sites": {
		Summary:         "Stop publishing a folder",
		Description:     "Takes the folder's website down. The files stay. Only an owner of the folder or an admin may.",
		Tags:            []string{"sites"},
		Request:         siteBody{},
		RequestRequired: true,
		RequestDesc:     "The folder",
		Response:        Site{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/sites", r.getSite),
		serverutil.ApiRoute("PUT", "/sites", r.publishSite),
		serverutil.ApiRoute("DELETE", "/sites", r.unpublishSite),
	}, routeOps)
}

// siteBody names a folder.
type siteBody struct {
	// DeviceSerial names the device; empty is the internal one.
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
}

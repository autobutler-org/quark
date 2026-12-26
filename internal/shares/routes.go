// Package shares manages expiring public share links (#1338). An owner of a
// file or folder (or an admin) creates a link through /api/v1/shares with an
// expiry duration and optional password; recipients open the link read-only at
// /s/<token> with no Quark session.
package shares

import (
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds what the /api/v1/shares router and the public /s/:token routes use.
type Deps struct {
	AuthRateLimiter *ratelimitutil.Limiter
	Database        *db.DatabaseSqlc
	EventBus        *eventbus.Bus
	Storage         *storageutil.StorageService
	VFSRegistry     vfs.Registry
	ZipSlots        *downloadutil.ZipSlots
	// Now overrides time.Now in tests. Nil uses time.Now().UTC().
	Now func() time.Time
}

func (d Deps) now() time.Time {
	if d.Now != nil {
		return d.Now().UTC()
	}
	return time.Now().UTC()
}

// NewRouter serves the authenticated /api/v1/shares management routes.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// Register mounts the public share link routes at /s/:token on the engine,
// outside /api, where no session is required.
func Register(engine *gin.Engine, deps Deps) {
	r := &router{deps: deps}
	engine.GET(PublicPrefix+":token", r.serveShare)
	engine.HEAD(PublicPrefix+":token", r.serveShare)
	engine.POST(PublicPrefix+":token", r.serveShare)
}

type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /shares": {
		Summary:     "List expiring public share links",
		Description: "Returns public share links, newest first. When relPath is set, returns the links for that exact path and requires ownership of the path or admin access. When relPath is omitted, returns every link created by the signed-in account, or every link on the Quark for an admin.",
		Tags:        []string{"shares"},
		Params: []serverutil.ParamSpec{
			{Name: "serial", In: "query", Description: "Device serial; empty is the internal device"},
			{Name: "relPath", In: "query", Description: "Optional file or folder path to filter by"},
		},
		Response: ListResult{},
		Errors:   []int{400, 401, 403, 404, 500},
	},
	"POST /shares": {
		Summary:         "Create an expiring public share link",
		Description:     "Creates a read-only public share link for a file or folder, served without sign-in at /s/<token>. Defaults to expiring after 7 days when expiresInSeconds is omitted; pass 0 for a link that never expires. Only an owner of the path or an admin may create a link. Whole devices, home roots, group roots, and the users and groups folders are refused. Publishes share_links_changed.",
		Tags:            []string{"shares"},
		Request:         createShareBody{},
		RequestRequired: true,
		RequestDesc:     "The file or folder, expiry duration, and optional password",
		ResponseStatus:  201,
		Response:        ShareLink{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"PATCH /shares/{id}": {
		Summary:     "Change or extend a share link's expiry",
		Description: "Sets a new expiry on an existing share link, including reviving an expired link before cleanup removes it. Pass positive expiresInSeconds for a new deadline from now, or 0 for a link that never expires. Allowed for the link's creator, an owner of its target path, or an admin. Publishes share_links_changed.",
		Tags:        []string{"shares"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Share link id"},
		},
		Request:         updateShareBody{},
		RequestRequired: true,
		RequestDesc:     "The new expiry duration in seconds (0 for never)",
		Response:        ShareLink{},
		Errors:          []int{400, 401, 403, 404, 500},
	},
	"DELETE /shares/{id}": {
		Summary:     "Revoke a public share link",
		Description: "Deletes a public share link immediately so it stops working at once. Allowed for the link's creator, an owner of its target path, or an admin. Publishes share_links_changed.",
		Tags:        []string{"shares"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Type: "integer", Required: true, Description: "Share link id"},
		},
		ResponseStatus: 204,
		Errors:         []int{400, 401, 403, 404, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/shares", r.listShares),
		serverutil.ApiRoute("POST", "/shares", r.createShare),
		serverutil.ApiRoute("PATCH", "/shares/:id", r.updateShare),
		serverutil.ApiRoute("DELETE", "/shares/:id", r.deleteShare),
	}, routeOps)
}

type createShareBody struct {
	// DeviceSerial names the device; empty is the internal one.
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// ExpiresInSeconds is how long the link stays active from now. Omitting it
	// defaults to 7 days (604800); 0 means the link never expires.
	ExpiresInSeconds *int64 `json:"expiresInSeconds,omitempty"`
	// Password optionally protects the link. Empty means no password.
	Password string `json:"password,omitempty"`
}

type updateShareBody struct {
	// ExpiresInSeconds sets a new expiry from now, or 0 for never expires.
	ExpiresInSeconds *int64 `json:"expiresInSeconds"`
}

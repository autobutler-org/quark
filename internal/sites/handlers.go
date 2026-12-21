package sites

import (
	"database/sql"
	"errors"
	"log/slog"
	"net/http"
	"path"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// siteSandbox gives every page of a site an origin of its own. Sites share the
// app's address, so without it any page someone publishes could read the
// signed-in visitor's session out of the app's storage. allow-same-origin must
// never be added.
const siteSandbox = "sandbox allow-downloads allow-forms allow-modals allow-popups " +
	"allow-popups-to-escape-sandbox allow-scripts"

func (r *router) getSite(c *gin.Context) *serverutil.Response {
	rel, resp := r.ownedPath(c, c.Query("serial"), c.Query("relPath"))
	if resp != nil {
		return resp
	}
	return respond(Find(c.Request.Context(), r.deps.Database.Queries, c.Query("serial"), rel))
}

func (r *router) publishSite(c *gin.Context) *serverutil.Response {
	var body siteBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(errNoFolder)
	}
	rel, resp := r.ownedPath(c, body.DeviceSerial, body.RelPath)
	if resp != nil {
		return resp
	}
	return respond(Publish(c.Request.Context(), r.deps, body.DeviceSerial, rel))
}

func (r *router) unpublishSite(c *gin.Context) *serverutil.Response {
	var body siteBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(errNoFolder)
	}
	rel, resp := r.ownedPath(c, body.DeviceSerial, body.RelPath)
	if resp != nil {
		return resp
	}
	return respond(Site{}, Unpublish(c.Request.Context(), r.deps.Database.Queries, body.DeviceSerial, rel))
}

// ownedPath canonicalizes the folder a request names, and refuses a caller who
// neither owns it nor is an admin.
func (r *router) ownedPath(c *gin.Context, serial, p string) (string, *serverutil.Response) {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return "", resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return "", resp
	}
	rel, err := accessutil.ShareablePath(access, serial, p)
	if err != nil {
		return "", serverutil.ErrorResponse(err)
	}
	return rel, nil
}

func respond(site Site, err error) *serverutil.Response {
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(site)
}

// serveSite answers a visitor to a published folder. It runs with no session,
// so everything it may read is decided by siteFS.
func (r *router) serveSite(c *gin.Context) {
	if r.deps.Database == nil {
		c.String(http.StatusServiceUnavailable, "503 service unavailable")
		return
	}
	slug := c.Param("slug")
	fsys, err := openSite(c.Request.Context(), r.deps, slug)
	if errors.Is(err, sql.ErrNoRows) || errors.Is(err, vfs.ErrNotFound) {
		c.String(http.StatusNotFound, "404 page not found")
		return
	}
	if err != nil {
		slog.Error("sites: could not open a published folder", "slug", slug, "err", err)
		c.String(http.StatusInternalServerError, "500 internal server error")
		return
	}

	// Revalidated every time, so an edit or a site taken down shows at once.
	c.Header("Cache-Control", "no-cache")
	c.Header("X-Content-Type-Options", "nosniff")
	// Browsers won't open a PDF in a sandbox, and its scripts never run as the
	// page. A path ending in "/" has no extension, so a folder named x.pdf
	// keeps the sandbox.
	if strings.EqualFold(path.Ext(c.Request.URL.Path), ".pdf") {
		c.Header("Content-Type", "application/pdf")
	} else {
		c.Header("Content-Security-Policy", siteSandbox)
	}
	http.StripPrefix(sitesPrefix+slug, http.FileServer(fsys)).ServeHTTP(c.Writer, c.Request)
}

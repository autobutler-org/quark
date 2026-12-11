// Package versions owns file version history storage and HTTP routes.
package versions

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"mime"
	"net/http"
	"path"
)

// VersionJSON is one snapshot of a file. fileversionutil builds it; the alias
// is what the endpoint annotations name it by.
type VersionJSON = Version

// SnapshotJSON answers a snapshot request.
type SnapshotJSON struct {
	// Version holds the file's content: the new snapshot, or the existing one
	// that already did when nothing was copied.
	Version VersionJSON `json:"version"`
	// Created is false when the content matched the newest snapshot, or an
	// auto snapshot came too soon after the last.
	Created bool `json:"created"`
}

// ListVersionsJSON is a file's versions, newest first.
type ListVersionsJSON struct {
	Versions []VersionJSON `json:"versions"`
}

// RestoreJSON answers a restore.
type RestoreJSON struct {
	// Restored is the version the file now holds.
	Restored VersionJSON `json:"restored"`
	// Backup holds what the file held before; restoring it undoes this one.
	Backup VersionJSON `json:"backup"`
}

// Deps holds the dependencies for the /api/v0/versions router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	FileVersions *Store
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

// NewRouter returns the router for /api/v0/versions.
func NewRouter(deps Deps) serverutil.Router {
	if deps.FileVersions == nil {
		deps.FileVersions = NewStore(NewStoreParams{})
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /versions": {
		Summary:     "List a file's versions",
		Description: "List the snapshots in a file's version history, newest first. A file with no history has none. Needs read access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		Response: ListVersionsJSON{},
		Errors:   []int{400, 404, 500},
	},
	"POST /versions": {
		Summary:         "Snapshot a file",
		Description:     "Copy a file's current content into its version history. A named version needs a label of up to 100 characters; an auto version within 10 minutes of the file's last one is skipped. Content identical to the newest version is not copied again: the answer names that version with created false, and naming it labels it. Needs write access on the file.",
		Tags:            []string{"versions"},
		Request:         createVersionRequest{},
		RequestRequired: true,
		RequestDesc:     "File and label",
		Response:        SnapshotJSON{},
		Errors:          []int{400, 403, 404, 413, 500},
	},
	"DELETE /versions/{id}": {
		Summary:     "Delete a named version",
		Description: "Delete a named version from a file's history. Auto versions are removed by retention only. Needs write access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		ResponseDesc: "Ok",
		Errors:       []int{400, 403, 404, 500},
	},
	"GET /versions/{id}/content": {
		Summary:     "Download a version",
		Description: "Stream one version's content, typed by the file's extension. Needs read access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		ResponseDesc: "The version's content",
		ResponseType: "application/octet-stream",
		Errors:       []int{400, 404, 500},
	},
	"POST /versions/{id}/restore": {
		Summary:     "Restore a version",
		Description: "Put a version's content back in the file. The file's current content is snapshotted first, labeled \"Before restore\", so restoring that snapshot undoes this. The file is replaced atomically, and an upload event announces it. Needs write access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
		},
		Response: RestoreJSON{},
		Errors:   []int{400, 403, 404, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/versions", r.createVersion),
		serverutil.ApiRoute("DELETE", "/versions/:id", r.deleteVersion),
		serverutil.ApiRoute("GET", "/versions/:id/content", r.getVersionContent),
		serverutil.ApiRoute("GET", "/versions", r.listVersions),
		serverutil.ApiRoute("POST", "/versions/:id/restore", r.restoreVersion),
	}, routeOps)
}

// createVersionRequest asks for a snapshot of the file at Path.
type createVersionRequest struct {
	// Path is the file, files-relative.
	Path string `json:"path" binding:"required"`
	// Kind is "named" (the default) or "auto".
	Kind string `json:"kind"`
	// Label names a named version, and is required for one.
	Label string `json:"label"`
}

// errNoFilesNamespace reports a server with no files namespace to keep
// versions in.
var errNoFilesNamespace = errors.New("version history is unavailable")

// prepare resolves what every versions handler needs: the files namespace and
// the caller's access to the file at p at level. A non-nil response is the
// answer to send instead.
func (r *router) prepare(c *gin.Context, p string, level accessutil.Level) (vfs.VFS, *serverutil.Response) {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return nil, resp
	}
	// Versions live on the internal device only, so there is no serial.
	if resp := apiutil.CheckAccess(access, "", p, level, apiutil.ErrFileNotFound); resp != nil {
		return nil, resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, "")
	if err != nil {
		return nil, serverutil.InternalServerError(errNoFilesNamespace)
	}
	return fsys, nil
}

func (r *router) createVersion(c *gin.Context) *serverutil.Response {
	var req createVersionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	fsys, refused := r.prepare(c, req.Path, accessutil.Write)
	if refused != nil {
		return refused
	}
	kind := Kind(req.Kind)
	if kind == "" {
		kind = KindNamed
	}
	res, err := r.deps.FileVersions.Snapshot(SnapshotParams{
		Ctx:      c.Request.Context(),
		FS:       fsys,
		Path:     req.Path,
		Kind:     kind,
		Label:    req.Label,
		AuthorID: apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(SnapshotJSON(res))
}

func (r *router) deleteVersion(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Write)
	if refused != nil {
		return refused
	}
	if err := r.deps.FileVersions.Delete(DeleteParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
		ID:   c.Param("id"),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *router) getVersionContent(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.Open(OpenParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
		ID:   c.Param("id"),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() { _ = res.Reader.Close() }()
	contentType := mime.TypeByExtension(path.Ext(p))
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	c.DataFromReader(http.StatusOK, res.Version.Size, contentType, res.Reader, map[string]string{
		"Content-Disposition": mime.FormatMediaType("attachment", map[string]string{"filename": path.Base(p)}),
	})
	return nil
}

func (r *router) listVersions(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.List(ListParams{
		Ctx:  c.Request.Context(),
		FS:   fsys,
		Path: p,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	versions := res.Versions
	if versions == nil {
		versions = []VersionJSON{}
	}
	return serverutil.Ok().WithData(ListVersionsJSON{Versions: versions})
}

func (r *router) restoreVersion(c *gin.Context) *serverutil.Response {
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Write)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.Restore(RestoreParams{
		Ctx:      c.Request.Context(),
		FS:       fsys,
		EventBus: r.deps.EventBus,
		Path:     p,
		ID:       c.Param("id"),
		AuthorID: apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(RestoreJSON(res))
}

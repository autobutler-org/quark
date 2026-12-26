// Package versions owns file version history storage and HTTP routes.
package versions

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"mime"
	"net/http"
	"path"
	"strconv"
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

// RetentionJSON is a folder's version retention and what its versions use.
type RetentionJSON struct {
	// Policy is what the folder keeps now.
	Policy Policy `json:"policy"`
	// Custom is false when the folder follows Default.
	Custom bool `json:"custom"`
	// Default is what a folder keeps when it sets nothing.
	Default Policy `json:"default"`
	// Usage counts every version in the folder, a trashed file's included.
	Usage Usage `json:"usage"`
}

// SetRetentionJSON answers a retention change.
type SetRetentionJSON struct {
	// Policy is what the folder keeps now.
	Policy Policy `json:"policy"`
	// JobID is the job that removes what the folder no longer keeps.
	JobID int64 `json:"jobId"`
}

// Deps holds the dependencies for the /api/v1/versions router.
type Deps struct {
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	FileVersions *Store
	// JobQueue runs the job a retention change queues.
	JobQueue    *jobutil.Queue
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the router for /api/v1/versions.
func NewRouter(deps Deps) serverutil.Router {
	if deps.FileVersions == nil {
		deps.FileVersions = NewStore(NewStoreParams{})
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /versions/retention": {
		Summary:     "Get a folder's version retention",
		Description: "How many automatic versions of each file in a folder are kept, and for how long, and how many versions its files hold and the space they use. The policy covers the files directly in the folder. Needs read access on the folder.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the folder; empty for the root"},
		},
		Response: RetentionJSON{},
		Errors:   []int{400, 404, 500},
	},
	"GET /versions/retention/preview": {
		Summary:     "Preview a folder's version retention",
		Description: "What setting a retention on a folder would remove, and removes nothing: the automatic versions past its count or age, and the history of files that are gone and not in the trash. Named versions and each file's newest version are never removed. Needs read access on the folder.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the folder; empty for the root"},
			{Name: "maxVersions", In: "query", Type: "integer", Required: true, Description: "Automatic versions kept per file, 1 to 200"},
			{Name: "maxAgeDays", In: "query", Type: "integer", Required: true, Description: "Days an automatic version is kept, 1 to 1825"},
		},
		Response: Usage{},
		Errors:   []int{400, 404, 500},
	},
	"PUT /versions/retention": {
		Summary:         "Set a folder's version retention",
		Description:     "Set how many automatic versions of each file in a folder are kept, and for how long, then queue a job that removes what the folder no longer keeps. The request removes nothing itself. Needs write access on the folder.",
		Tags:            []string{"versions"},
		Request:         setRetentionRequest{},
		RequestRequired: true,
		RequestDesc:     "Folder and retention",
		Response:        SetRetentionJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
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
		Description: "Stream one version's content, typed by the file's extension. A Range request is answered with 206 and only the bytes asked for, so a video version seeks. Needs read access on the file.",
		Tags:        []string{"versions"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "Version id"},
			{Name: "path", In: "query", Required: true, Description: "Files-relative path of the file"},
			{Name: "token", In: "query", Description: "Session token, for a video player that cannot send an Authorization header"},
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
		// A video player cannot send an Authorization header, so the content
		// takes the session token in the query, as a file download does.
		serverutil.ApiRoute("GET", "/versions/:id/content", r.getVersionContent, serverutil.WithQueryToken()),
		serverutil.ApiRoute("GET", "/versions", r.listVersions),
		serverutil.ApiRoute("POST", "/versions/:id/restore", r.restoreVersion),
		serverutil.ApiRoute("GET", "/versions/retention", r.getRetention),
		serverutil.ApiRoute("GET", "/versions/retention/preview", r.previewRetention),
		serverutil.ApiRoute("PUT", "/versions/retention", r.setRetention),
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

// setRetentionRequest sets a folder's retention.
type setRetentionRequest struct {
	// Path is the folder, files-relative; empty for the root.
	Path string `json:"path"`
	// MaxVersions is how many automatic versions each file keeps, 1 to 200.
	MaxVersions int `json:"maxVersions"`
	// MaxAgeDays is how many days an automatic version is kept, 1 to 1825.
	MaxAgeDays int `json:"maxAgeDays"`
}

// errNoFilesNamespace reports a server with no files namespace to keep
// versions in.
var errNoFilesNamespace = errors.New("version history is unavailable")

// prepare resolves what every versions handler needs: the files namespace and
// the caller's access to the file at p at level. A non-nil response is the
// answer to send instead.
func (r *router) prepare(c *gin.Context, p string, level accessutil.Level) (vfs.VFS, *serverutil.Response) {
	if resp := apiutil.RequireApp(c, r.deps.Database, apiutil.FileWriteApps(p)...); resp != nil {
		return nil, resp
	}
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
	defer func() { _ = res.File.Close() }()
	contentType := vfs.MimeTypeForName(path.Base(p))
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	c.Header("Content-Type", contentType)
	c.Header("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": path.Base(p)}))
	// The snapshot seeks, so http.ServeContent answers a Range request with
	// only the bytes asked for: a video version plays and seeks without
	// being downloaded whole.
	http.ServeContent(c.Writer, c.Request, path.Base(p), res.ModTime, res.File)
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

func (r *router) getRetention(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	p := c.Query("path")
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	res, err := r.deps.FileVersions.Retention(RetentionParams{Ctx: c.Request.Context(), FS: fsys, Dir: p})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(RetentionJSON{
		Policy: res.Policy, Custom: res.Custom, Default: DefaultPolicy, Usage: res.Usage,
	})
}

func (r *router) previewRetention(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	p := c.Query("path")
	policy, err := policyFromQuery(c)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	fsys, refused := r.prepare(c, p, accessutil.Read)
	if refused != nil {
		return refused
	}
	ctx := c.Request.Context()
	var restorable func(string) bool
	if trasher, ok := fsys.(vfs.Trasher); ok {
		if restorable, err = sidecarutil.Restorable(ctx, trasher); err != nil {
			return serverutil.InternalServerError(err)
		}
	}
	removed, err := r.deps.FileVersions.PreviewRetention(PreviewRetentionParams{
		Ctx: ctx, FS: fsys, Dir: p, Policy: policy, Restorable: restorable,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(removed)
}

func (r *router) setRetention(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	var req setRetentionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	fsys, refused := r.prepare(c, req.Path, accessutil.Write)
	if refused != nil {
		return refused
	}
	if r.deps.JobQueue == nil {
		return serverutil.InternalServerError(errNoJobQueue)
	}
	ctx := c.Request.Context()
	policy := Policy{MaxVersions: req.MaxVersions, MaxAgeDays: req.MaxAgeDays}
	if err := r.deps.FileVersions.SetRetention(SetRetentionParams{
		Ctx: ctx, FS: fsys, Dir: req.Path, Policy: policy,
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	dir := sidecarutil.CleanDir(req.Path)
	name := "Apply version history settings to " + path.Base(dir)
	if dir == "" {
		name = "Apply version history settings to Files"
	}
	queued, err := r.deps.JobQueue.Enqueue(ctx, jobutil.EnqueueParams{
		Kind:   RetentionKind,
		Name:   name,
		Params: retentionJobParams{RelPath: dir},
		UserID: apiutil.OptionalCallerID(c),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(SetRetentionJSON{Policy: policy, JobID: queued.Job.ID})
}

// errNoJobQueue reports a server with no job queue to apply a retention on.
var errNoJobQueue = errors.New("version retention is unavailable")

// policyFromQuery reads the maxVersions and maxAgeDays query parameters.
func policyFromQuery(c *gin.Context) (Policy, error) {
	maxVersions, err1 := strconv.Atoi(c.Query("maxVersions"))
	maxAgeDays, err2 := strconv.Atoi(c.Query("maxAgeDays"))
	policy := Policy{MaxVersions: maxVersions, MaxAgeDays: maxAgeDays}
	if err1 != nil || err2 != nil || !policy.Valid() {
		return Policy{}, ErrInvalidPolicy
	}
	return policy, nil
}

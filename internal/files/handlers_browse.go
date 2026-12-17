package files

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"net/http"
	"path"
	"slices"
	"strings"
)

func (r *router) listFiles(c *gin.Context) *serverutil.Response {
	rootDir := c.Query("rootDir")
	serials := c.QueryArray("serial")
	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return resp
	}
	if !unrestricted {
		if rootDir == "" || !slices.Contains(callerApps, authutil.AppSlides) {
			return serverutil.Forbidden(authutil.ErrAppNotGranted)
		}
		checkSerials := serials
		if len(checkSerials) == 0 {
			checkSerials = []string{""}
		}
		for _, serial := range checkSerials {
			if !isSlideMediaPath(c.Request.Context(), r.deps.VFSRegistry, serial, rootDir) {
				return serverutil.Forbidden(authutil.ErrAppNotGranted)
			}
		}
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := ListFiles(ListFilesParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Access:   access,
		RootDir:  rootDir,
		Serials:  serials,
		Index:    r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

func (r *router) listFilesByType(c *gin.Context) *serverutil.Response {
	fileTypeParam := c.Query("fileType")
	if fileTypeParam == "" {
		return serverutil.BadRequest(nil)
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, apiutil.FileTypeReadApps(storageutil.FileType(fileTypeParam))...); resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	mirror, err := deviceutil.DefaultStorageSerial(deviceutil.DefaultStorageSerialParams{
		Ctx:      c.Request.Context(),
		Database: r.deps.Database,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}

	result, err := ListByType(ListByTypeParams{
		Ctx:          c.Request.Context(),
		Registry:     r.deps.VFSRegistry,
		Serials:      c.QueryArray("serial"),
		Access:       access,
		Visibility:   view,
		FileType:     storageutil.FileType(fileTypeParam),
		MirrorSerial: mirror.Serial,
		Index:        r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

func (r *router) listFilesByTag(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	principal, resp := apiutil.Principal(c)
	if resp != nil {
		return resp
	}
	rawTags := c.QueryArray("tag")
	if len(rawTags) == 0 {
		return serverutil.BadRequest(errTagIDRequired)
	}
	tagIDs, err := photos.ParseTagIDs(rawTags)
	if err != nil {
		return serverutil.ErrorResponse(mapFileTagErr(err))
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}
	result, err := ListByTag(ListByTagParams{
		Ctx:        c.Request.Context(),
		Database:   r.deps.Database,
		Registry:   r.deps.VFSRegistry,
		UserID:     principal.UserID,
		Access:     access,
		Visibility: view,
		TagIDs:     tagIDs,
		Serials:    c.QueryArray("serial"),
		Index:      r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

func (r *router) listRecentFiles(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	result, err := ListRecent(ListRecentParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		Serials:    c.QueryArray("serial"),
		Access:     access,
		Visibility: view,
		Limit:      ParseRecentLimit(c.Query("limit")),
		Index:      r.deps.FileIndex,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

type StatFileJSON struct {
	IsDir    bool   `json:"isDir"`
	FileType string `json:"fileType"` // Kept for older clients; route viewers by file name instead
	Name     string `json:"name"`
}

func (r *router) statFile(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	serial := c.Query("serial")
	callerApps, unrestricted, resp := r.requireReadFileApp(c, serial, filePath)
	if resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	if _, resp := r.gateServable(c, serial, filePath); resp != nil {
		return resp
	}

	// The namespace of the device the request names: the serial used to be
	// dropped here, so a device path was stat-ed on the internal drive (#2642).
	fsys, err := FilesVFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	fi, err := fsys.Stat(c.Request.Context(), filePath)
	if errors.Is(err, vfs.ErrNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	// A folder named like an owned document (e.g. "secret.qdoc/") is still a
	// folder: only deck media directories are readable without AppFiles (#4121).
	if !unrestricted && fi.IsDir && !canAccessSlideMediaDir(c.Request.Context(), r.deps.VFSRegistry, callerApps, serial, filePath) {
		return serverutil.Forbidden(authutil.ErrAppNotGranted)
	}
	// A folder is a folder whatever it is named: "things.qdoc/" is not a
	// document, which is what deep-link resolution asks this to tell apart.
	fileType := storageutil.FileTypeFolder
	if !fi.IsDir {
		fileType = storageutil.DetermineFileTypeFromPath(fi.Path)
	}
	return serverutil.Ok().WithData(StatFileJSON{
		IsDir:    fi.IsDir,
		FileType: string(fileType),
		Name:     fi.Name,
	})
}

func (r *router) searchFiles(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	access, view, resp := apiutil.LoadAccessAndView(c, r.deps.Database, r.deps.Storage, r.deps.PhotoUnlocks)
	if resp != nil {
		return resp
	}

	result, err := SearchFiles(SearchFilesParams{
		Ctx:        c.Request.Context(),
		Index:      r.deps.FileIndex,
		Registry:   r.deps.VFSRegistry,
		Query:      c.Query("query"),
		Serials:    c.QueryArray("serial"),
		Access:     access,
		Visibility: view,
	})
	if err != nil {
		if errors.Is(err, ErrNoFilesNamespace) {
			// A registry without the namespace is a misconfigured server, not
			// something to describe to the client.
			return serverutil.InternalServerError(nil)
		}
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Files)
}

// ContentSearchResult is the JSON shape for a single content search hit.
type ContentSearchResult struct {
	// Serial is the storage device serial number.
	Serial string `json:"serial"`
	// RelPath is the path to the file relative to the device's FilesDir.
	RelPath string `json:"relPath"`
	// Snippet is a highlighted excerpt around the matched terms.
	// Matched terms are enclosed in <b> tags.
	Snippet string `json:"snippet"`
}

func (r *router) searchContent(c *gin.Context) *serverutil.Response {
	q := strings.TrimSpace(c.Query("q"))
	if q == "" {
		return serverutil.BadRequest(nil)
	}

	limit := searchutil.ParseLimit(c.Query("limit"))

	if r.deps.Database == nil || r.deps.Database.Db == nil {
		return serverutil.InternalServerError(apiutil.ErrDatabaseUnavailable)
	}

	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	var allowed func(searchutil.SearchResult) bool
	if !unrestricted {
		allowed = func(hit searchutil.SearchResult) bool {
			return hasAnyApp(callerApps, apiutil.FileReadApps(hit.RelPath))
		}
	}
	found, err := searchutil.SearchReadable(searchutil.SearchReadableParams{
		Ctx:     c.Request.Context(),
		DB:      r.deps.Database.Db,
		Query:   q,
		Limit:   limit,
		Access:  access,
		Allowed: allowed,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	results := found.Results

	out := make([]ContentSearchResult, len(results))
	for i, hit := range results {
		out[i] = ContentSearchResult{
			Serial:  hit.Serial,
			RelPath: hit.RelPath,
			Snippet: hit.Snippet,
		}
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) newFolder(c *gin.Context) *serverutil.Response {
	folderDir := c.Param("folderDir")
	folderName := c.PostForm("folderName")
	serial := c.Query("serial")

	if folderDir == "" {
		return serverutil.BadRequest(errors.New("folderDir is required"))
	}
	if folderName == "" {
		return serverutil.BadRequest(errors.New("folderName is required"))
	}

	callerApps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return resp
	}
	if !unrestricted && !canAccessSlideMediaDir(c.Request.Context(), r.deps.VFSRegistry, callerApps, serial, path.Join(folderDir, folderName)) {
		return serverutil.Forbidden(authutil.ErrAppNotGranted)
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, folderDir, accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
		return resp
	}

	result, err := CreateFolder(CreateFolderParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		EventBus:   r.deps.EventBus,
		FolderDir:  folderDir,
		FolderName: folderName,
		Serial:     serial,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if result.Created {
		accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.Path)
	}
	return serverutil.Ok()
}

func (r *router) moveFile(c *gin.Context) *serverutil.Response {
	var req moveFileRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := r.requireWriteFileApps(
		c,
		serialPath{serial: req.OldDeviceSerial, path: req.OldFilePath},
		serialPath{serial: req.NewDeviceSerial, path: req.NewFilePath},
	); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Moving things into a home or group folder is fine; moving the folder
	// itself is not.
	if refused := refuseHomeRoot(access, req.OldDeviceSerial, req.OldFilePath); refused != nil {
		return refused
	}
	for _, target := range []struct{ serial, path string }{
		{req.OldDeviceSerial, req.OldFilePath},
		{req.NewDeviceSerial, path.Dir(req.NewFilePath)},
	} {
		if resp := apiutil.CheckAccess(access, target.serial, target.path, accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
			return resp
		}
	}

	if err := MoveFile(MoveFileParams{
		Ctx:             c.Request.Context(),
		Registry:        r.deps.VFSRegistry,
		EventBus:        r.deps.EventBus,
		Database:        r.deps.Database,
		OldFilePath:     req.OldFilePath,
		NewFilePath:     req.NewFilePath,
		OldDeviceSerial: req.OldDeviceSerial,
		NewDeviceSerial: req.NewDeviceSerial,
		// A move that lands on an editor document snapshots it first (#2992).
		BeforeOverwrite: r.beforeSave(c, req.NewDeviceSerial),
	}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *router) deleteFiles(c *gin.Context) *serverutil.Response {
	filePaths := c.QueryArray("filePaths")
	if len(filePaths) == 0 {
		return serverutil.BadRequest(errors.New("filePaths query parameter is required and must contain at least one file path"))
	}
	params := DeleteFilesParams{
		RootDir:   c.Query("rootDir"),
		FilePaths: filePaths,
		Serial:    c.Query("serial"),
	}
	// A batch that could never succeed is refused before any path is checked.
	if err := ValidateDeleteFiles(params); err != nil {
		return serverutil.ErrorResponse(err)
	}

	targets := make([]serialPath, len(filePaths))
	for i, p := range filePaths {
		targets[i] = serialPath{serial: params.Serial, path: path.Join(params.RootDir, p)}
	}
	if resp := r.requireWriteFileApps(c, targets...); resp != nil {
		return resp
	}

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Every path is checked before any is trashed, so a batch the caller may
	// only partly change changes nothing.
	for _, p := range filePaths {
		if refused := refuseHomeRoot(access, params.Serial, path.Join(params.RootDir, p)); refused != nil {
			return refused
		}
		if resp := apiutil.CheckAccess(access, params.Serial, path.Join(params.RootDir, p), accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
			return resp
		}
	}

	params.Background = r.deps.Background
	params.Registry = r.deps.VFSRegistry
	params.EventBus = r.deps.EventBus
	params.Database = r.deps.Database
	params.TrashedBy = access.Principal().UserID
	if err := DeleteFiles(params); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *router) setModifiedTime(c *gin.Context) *serverutil.Response {
	var req setModifiedTimeRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if resp := r.requireWriteFileApps(c, serialPath{serial: req.Serial, path: req.FilePath}); resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, req.Serial, req.FilePath, accessutil.Write, apiutil.ErrFileNotFound); resp != nil {
		return resp
	}

	result, err := SetModifiedTime(SetModifiedTimeParams{
		Ctx:        c.Request.Context(),
		Registry:   r.deps.VFSRegistry,
		EventBus:   r.deps.EventBus,
		Serial:     req.Serial,
		FilePath:   req.FilePath,
		ModifiedAt: req.ModifiedAt,
	})
	if errors.Is(err, ErrModifiedTimeUnsupported) {
		return serverutil.NewResponse().WithStatusCode(http.StatusNotImplemented).WithError(err)
	}
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(ModifiedTimeJSON{
		Name:       result.Name,
		ModifiedAt: result.ModTime,
	})
}

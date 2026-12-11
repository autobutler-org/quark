package files

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"net/http"
	"path"
	"strings"
)

func (r *router) listFiles(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}

	result, err := ListFiles(ListFilesParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Access:   access,
		RootDir:  c.Query("rootDir"),
		Serials:  c.QueryArray("serial"),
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

func (r *router) listRecentFiles(c *gin.Context) *serverutil.Response {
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

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(c.Query("serial"), filePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	if _, resp := r.gateServable(c, c.Query("serial"), filePath); resp != nil {
		return resp
	}

	// The namespace of the device the request names: the serial used to be
	// dropped here, so a device path was stat-ed on the internal drive (#2642).
	fsys, err := FilesVFS(r.deps.VFSRegistry, c.Query("serial"))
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

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	found, err := searchutil.SearchReadable(searchutil.SearchReadableParams{
		Ctx:    c.Request.Context(),
		DB:     r.deps.Database.Db,
		Query:  q,
		Limit:  limit,
		Access: access,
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

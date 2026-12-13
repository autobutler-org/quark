package takeout

import (
	"errors"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies for the /api/v0/photos/takeout-imports router.
type Deps struct {
	Database    *db.DatabaseSqlc
	JobQueue    *jobutil.Queue
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter returns the router for /api/v0/photos/takeout-imports.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// router serves the Google Takeout import routes.
type router struct {
	deps Deps
}

var routeOps = map[string]serverutil.OperationSpec{
	"POST /photos/takeout-imports": {
		Summary:         "Import a Google Takeout photo export",
		Description:     "Queues a takeout-import job that reads a Google Takeout export of Google Photos (#4446): the zip named and every other zip of the same export beside it (takeout-...-001.zip, takeout-...-002.zip and so on), streamed in place. Each photo and video is stored once in a \"Google Photos\" folder beside the zips, dated by its JSON sidecar's photoTakenTime, which wins over its EXIF date without the file being rewritten; one without a sidecar keeps its EXIF date. Every album folder becomes an album of the same name, or adds to the caller's album of that name. A photo the caller already has, by content, is not stored again but is added to its albums. Sidecars are never copied. When it ends the job writes \"Import summary.txt\" into the folder: photos imported, albums created, and each item skipped and why. Running the same import again stores nothing.",
		Tags:            []string{"photos"},
		Request:         startImportRequest{},
		RequestRequired: true,
		RequestDesc:     "One zip of the export",
		ResponseStatus:  202,
		ResponseDesc:    "The import, queued",
		Response:        ImportJSON{},
		Errors:          []int{400, 403, 404, 500},
	},
}

// Routes lists the routes the router serves.
func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/photos/takeout-imports", r.startImport),
	}, routeOps)
}

// startImportRequest names one zip of a Google Takeout export to import.
type startImportRequest struct {
	// DeviceSerial is the drive the zip is on; "" is the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// ArchivePath is the zip. The other zips of the same export beside it
	// are imported with it.
	ArchivePath string `json:"archivePath" binding:"required"`
}

// ImportJSON is a queued Google Takeout import.
type ImportJSON struct {
	// JobID is the takeout-import job, to follow under /jobs.
	JobID int64 `json:"jobId"`
	// DeviceSerial and RelPath are the folder the photos go to, where the
	// import writes its summary when it ends.
	DeviceSerial string `json:"deviceSerial"`
	RelPath      string `json:"relPath"`
	// Archives are the zips of the export the import reads.
	Archives []string `json:"archives"`
}

// startImport queues the import of the export a zip belongs to.
func (r *router) startImport(c *gin.Context) *serverutil.Response {
	var req startImportRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid import request"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := StartImport(StartImportParams{
		Ctx:         c.Request.Context(),
		Registry:    r.deps.VFSRegistry,
		Queue:       r.deps.JobQueue,
		Access:      access,
		Serial:      req.DeviceSerial,
		ArchivePath: req.ArchivePath,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Accepted().WithData(ImportJSON{
		JobID:        result.JobID,
		DeviceSerial: result.Serial,
		RelPath:      result.RelPath,
		Archives:     result.Archives,
	})
}

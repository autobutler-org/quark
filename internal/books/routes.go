package books

import (
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"maps"
	"slices"
)

// Deps holds the dependencies required by the /api/v0/books router.
type Deps struct {
	Database    *db.DatabaseSqlc
	FileIndex   *indexutil.FileIndex
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /books": {
		Summary:     "List books",
		Description: "Finds every PDF and EPUB on every managed drive. deviceSerial is empty for the internal drive.",
		Tags:        []string{"books"},
		Response:    []BookJSON{},
		Errors:      []int{500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/books", r.listBooks),
	}, routeOps)
}

type BookJSON struct {
	RelPath  string `json:"relPath"`
	FileName string `json:"fileName"`
	Size     int64  `json:"size"`
	Type     string `json:"type"`
	MTime    int64  `json:"mtime"`
	// DeviceSerial is the drive the book is on. Empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
}

func (r *router) listBooks(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	// Every managed drive. The internal drive answers to the empty serial
	// (#2647, #3712). A server with no internal namespace is misconfigured.
	namespaces := vfs.FilesNamespaces(r.deps.VFSRegistry)
	if _, ok := namespaces[""]; !ok {
		return serverutil.InternalServerError(nil)
	}

	result := make([]BookJSON, 0)
	for _, serial := range slices.Sorted(maps.Keys(namespaces)) {
		found, err := FindBooks(c.Request.Context(), FindBooksParams{
			FS:     namespaces[serial],
			Index:  r.deps.FileIndex,
			Serial: serial,
		})
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		for _, book := range found.Books {
			if !access.Check(serial, book.Path, accessutil.Read).Readable {
				continue
			}
			result = append(result, BookJSON{
				RelPath:      book.Path,
				FileName:     book.Name,
				Size:         book.Size,
				MTime:        book.ModTime.Unix(),
				Type:         string(storageutil.DetermineFileTypeFromPath(book.Name)),
				DeviceSerial: serial,
			})
		}
	}

	return serverutil.Ok().WithData(result)
}

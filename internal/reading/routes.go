package reading

import (
	"errors"
	"slices"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies required by the reading router.
type Deps struct {
	Database    *db.DatabaseSqlc
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter serves /reading: the caller's own place in each book.
func NewRouter(deps Deps) serverutil.Router {
	return &router{deps: deps}
}

// errBookNotFound is answered for a book that is absent, on a drive that is
// not attached, or that the caller may not read.
var errBookNotFound = errors.New("book not found")

var routeOps = map[string]serverutil.OperationSpec{
	"GET /reading": {
		Summary:     "Get the caller's place in a book",
		Description: "Returns the caller's own place in the book: the reader's locator, progress from 0 to 1, whether it is finished, the name of the device that saved it, and when it was started, finished and last read. All zero with no times when the book is unread. Needs read access on the book.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the book"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: State{},
		Errors:   []int{400, 404, 500},
	},
	"GET /reading/recent": {
		Summary:     "List the books the caller has started and not finished",
		Description: "Returns the caller's own started, unfinished books for a Continue reading row, the most recently read first. Books that are gone, on a device that is not attached, or that the caller can no longer read are left out.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "limit", In: "query", Description: "Most entries to return, 1 to 50; 50 when absent or out of range"},
		},
		Response: []Recent{},
		Errors:   []int{500},
	},
	"PUT /reading": {
		Summary:         "Save the caller's place in a book",
		Description:     "Stores where the caller has got to. The locator is the reader's own spelling of the place, up to 512 bytes, and is not read by the server. Progress 1 marks the book finished; an earlier place keeps a finished book finished. Needs read access on the book.",
		Tags:            []string{"reading"},
		Request:         saveRequest{},
		RequestRequired: true,
		RequestDesc:     "Book reference, locator, progress from 0 to 1 and the saving device's name",
		Response:        State{},
		Errors:          []int{400, 404, 500},
	},
	"PUT /reading/finished": {
		Summary:         "Mark a book finished or unread for the caller",
		Description:     "Marking a book finished keeps the caller's place and sets progress to 1. Marking it unread forgets the caller's state for it, place included, and returns the zero state. Needs read access on the book.",
		Tags:            []string{"reading"},
		Request:         setFinishedRequest{},
		RequestRequired: true,
		RequestDesc:     "Book reference and the finished flag",
		Response:        State{},
		Errors:          []int{400, 404, 500},
	},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/reading", r.getState),
		serverutil.ApiRoute("GET", "/reading/recent", r.listRecent),
		serverutil.ApiRoute("PUT", "/reading", r.saveState),
		serverutil.ApiRoute("PUT", "/reading/finished", r.setFinished),
	}, routeOps)
}

type saveRequest struct {
	RelPath      string  `json:"relPath"`
	DeviceSerial string  `json:"deviceSerial"`
	Locator      string  `json:"locator"`
	Progress     float64 `json:"progress"`
	DeviceName   string  `json:"deviceName"`
}

type setFinishedRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	Finished     bool   `json:"finished"`
	DeviceName   string `json:"deviceName"`
}

// caller is who a request is for and what decides which books it may name.
type caller struct {
	userID int64
	// readable reports whether the caller may read the book at a path: its
	// access grants it, and its app grants reach that kind of file.
	readable func(deviceSerial, relPath string) bool
}

func (r *router) loadCaller(c *gin.Context) (caller, *serverutil.Response) {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return caller{}, resp
	}
	// An account granted Books but not Files reaches only the files Books
	// opens (#4121).
	apps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return caller{}, resp
	}
	readable := func(deviceSerial, relPath string) bool {
		if !unrestricted && !slices.ContainsFunc(apiutil.FileReadApps(relPath), func(app string) bool {
			return slices.Contains(apps, app)
		}) {
			return false
		}
		return access.Check(deviceSerial, relPath, accessutil.Read).Readable
	}
	return caller{userID: access.Principal().UserID, readable: readable}, nil
}

// exists reports whether a file is at relPath on the device: false for a
// folder, a missing file, or a drive that is not attached.
func (r *router) exists(c *gin.Context, deviceSerial, relPath string) (bool, error) {
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, deviceSerial)
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	info, err := fsys.Stat(c.Request.Context(), relPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return false, nil
	}
	return err == nil && !info.IsDir, err
}

// resolveBook checks that the caller may read the book a request names and
// that it is a file, so nobody stores state against a path that holds
// nothing. A non-nil response is the refusal to send.
func (r *router) resolveBook(c *gin.Context, deviceSerial, relPath string) (int64, *serverutil.Response) {
	if relPath == "" {
		return 0, serverutil.BadRequest(errors.New("relPath is required"))
	}
	who, resp := r.loadCaller(c)
	if resp != nil {
		return 0, resp
	}
	if !who.readable(deviceSerial, relPath) {
		return 0, serverutil.NotFound(errBookNotFound)
	}
	ok, err := r.exists(c, deviceSerial, relPath)
	if err != nil {
		return 0, serverutil.InternalServerError(err)
	}
	if !ok {
		return 0, serverutil.NotFound(errBookNotFound)
	}
	return who.userID, nil
}

// stateResponse answers with a reading state, or with the failure that kept
// it from being read or stored.
func stateResponse(state State, err error) *serverutil.Response {
	if errors.Is(err, ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(state)
}

func (r *router) getState(c *gin.Context) *serverutil.Response {
	deviceSerial, relPath := c.Query("deviceSerial"), c.Query("relPath")
	userID, refusal := r.resolveBook(c, deviceSerial, relPath)
	if refusal != nil {
		return refusal
	}
	result, err := Get(c.Request.Context(), GetParams{
		Queries:      r.deps.Database.Queries,
		UserID:       userID,
		DeviceSerial: deviceSerial,
		RelPath:      relPath,
	})
	return stateResponse(result.State, err)
}

func (r *router) saveState(c *gin.Context) *serverutil.Response {
	var req saveRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, refusal := r.resolveBook(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := Save(c.Request.Context(), SaveParams{
		Queries:      r.deps.Database.Queries,
		UserID:       userID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
		Locator:      req.Locator,
		Progress:     req.Progress,
		DeviceName:   req.DeviceName,
	})
	return stateResponse(result.State, err)
}

func (r *router) setFinished(c *gin.Context) *serverutil.Response {
	var req setFinishedRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, refusal := r.resolveBook(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := SetFinished(c.Request.Context(), SetFinishedParams{
		Queries:      r.deps.Database.Queries,
		UserID:       userID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
		Finished:     req.Finished,
		DeviceName:   req.DeviceName,
	})
	return stateResponse(result.State, err)
}

func (r *router) listRecent(c *gin.Context) *serverutil.Response {
	who, resp := r.loadCaller(c)
	if resp != nil {
		return resp
	}
	keep := func(deviceSerial, relPath string) (bool, error) {
		if !who.readable(deviceSerial, relPath) {
			return false, nil
		}
		return r.exists(c, deviceSerial, relPath)
	}
	limit := apiutil.ParseLimit(c)
	if limit <= 0 || limit > MaxRecent {
		limit = MaxRecent
	}
	result, err := ListRecent(c.Request.Context(), ListRecentParams{
		Queries: r.deps.Database.Queries,
		UserID:  who.userID,
		Limit:   int(limit),
		Keep:    keep,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Books)
}

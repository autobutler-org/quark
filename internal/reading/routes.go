package reading

import (
	"errors"
	"net/http"
	"slices"
	"time"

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
		Description:     "Stores where the caller has got to. The locator is the reader's own spelling of the place, up to 512 bytes, and is not read by the server. Progress 1 marks the book finished; an earlier place keeps a finished book finished. Optional clientUpdatedAt (RFC 3339, clamped to <= server time) enables conflict-safe offline sync: if a newer place is already stored, the newer winning state is returned unchanged. Needs read access on the book.",
		Tags:            []string{"reading"},
		Request:         saveRequest{},
		RequestRequired: true,
		RequestDesc:     "Book reference, locator, progress from 0 to 1, saving device name, and optional clientUpdatedAt",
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
	"GET /reading/annotations": {
		Summary:     "List the caller's bookmarks and highlights in a book",
		Description: "Returns the caller's own bookmarks and highlights in the book, with their notes, in reading order: by where each starts, then by when it was made. Another account's marks are never listed. Needs read access on the book.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "relPath", In: "query", Required: true, Description: "Files-relative path of the book"},
			{Name: "deviceSerial", In: "query", Description: "Device serial number; empty for the internal drive"},
		},
		Response: []Annotation{},
		Errors:   []int{400, 404, 500},
	},
	"GET /reading/annotations/books": {
		Summary:     "List the books the caller has marked",
		Description: "Returns the books the caller holds bookmarks or highlights in, the one marked most recently first, each with its title in the library, how many bookmarks and highlights it holds, how many of those carry a note, and when one was last made or changed. At most 200 books. Books that are gone, on a device that is not attached, or that the caller can no longer read are left out; their marks are kept. Another account's marks are never counted.",
		Tags:        []string{"reading"},
		Response:    []MarkedBook{},
		Errors:      []int{500},
	},
	"PUT /reading/annotations/{id}": {
		Summary:     "Create or replace one of the caller's bookmarks or highlights",
		Description: "Stores a mark under the UUID the client made for it, so a mark made with no connection keeps its id. A bookmark needs a start locator and a highlight a start and an end; both are the reader's own spelling, up to 512 bytes each. The excerpt holds at most 1,000 characters and the note 10,000. The color is yellow, green, blue or pink, yellow when absent. An id already used by another account, or for a mark in another book, is a 409, as is a new mark in a book already holding 10,000 of the caller's. Needs read access on the book.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The mark's UUID, made by the client"},
		},
		Request:         annotationRequest{},
		RequestRequired: true,
		RequestDesc:     "Book reference and the mark's kind, locators, progress, excerpt, note and color",
		Response:        Annotation{},
		Errors:          []int{400, 404, 409, 500},
	},
	"DELETE /reading/annotations/{id}": {
		Summary:     "Delete one of the caller's bookmarks or highlights",
		Description: "Deletes the mark and its note. An id the caller holds no mark under, another account's mark included, is a 404.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "id", In: "path", Required: true, Description: "The mark's UUID"},
		},
		ResponseStatus: 204,
		Errors:         []int{404, 500},
	},
	"POST /reading/time": {
		Summary:         "Record daily reading time for a book",
		Description:     "Adds reading seconds for the caller to a book on the reader's local YYYY-MM-DD day (#4917). Single calls are clamped to 600 seconds (10 minutes) and each day's total across all books to 86,400 seconds (24 hours). When the caller has readingHistoryEnabled turned off in /settings/me, stores nothing and returns recorded=false. Needs read access on the book.",
		Tags:            []string{"reading"},
		Request:         recordTimeRequest{},
		RequestRequired: true,
		RequestDesc:     "Book reference, local YYYY-MM-DD day, non-negative seconds read, and optional book title",
		Response:        RecordedTime{},
		Errors:          []int{400, 404, 500},
	},
	"GET /reading/stats": {
		Summary:     "Get the caller's reading statistics for a date range",
		Description: "Returns the caller's own reading seconds per day and per book in the inclusive [from, to] YYYY-MM-DD range, books finished in that range (from reading_state, excluding gone or unreadable books), and current and longest consecutive-day reading streaks across their history (#4917). Deleted books keep their past seconds under their last known title with deleted=true. currentStreakDays is anchored at to (counting a streak ending on to or the day before to). Strictly per account.",
		Tags:        []string{"reading"},
		Params: []serverutil.ParamSpec{
			{Name: "from", In: "query", Required: true, Description: "Inclusive start date in YYYY-MM-DD format"},
			{Name: "to", In: "query", Required: true, Description: "Inclusive end date in YYYY-MM-DD format (on or after from)"},
		},
		Response: Stats{},
		Errors:   []int{400, 500},
	},
	"DELETE /reading/history": {
		Summary:        "Clear the caller's reading history",
		Description:    "Deletes all of the caller's recorded daily reading time rows, active and deleted-book totals alike (#4917). Affects only the caller's reading_days rows; reading place, finished status and annotations are kept.",
		Tags:           []string{"reading"},
		ResponseStatus: 204,
		Errors:         []int{500},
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
		serverutil.ApiRoute("GET", "/reading/annotations", r.listAnnotations),
		serverutil.ApiRoute("GET", "/reading/annotations/books", r.listMarkedBooks),
		serverutil.ApiRoute("PUT", "/reading/annotations/:id", r.upsertAnnotation),
		serverutil.ApiRoute("DELETE", "/reading/annotations/:id", r.deleteAnnotation),
		serverutil.ApiRoute("POST", "/reading/time", r.recordTime),
		serverutil.ApiRoute("GET", "/reading/stats", r.getStats),
		serverutil.ApiRoute("DELETE", "/reading/history", r.clearHistory),
	}, routeOps)
}

type saveRequest struct {
	RelPath         string  `json:"relPath"`
	DeviceSerial    string  `json:"deviceSerial"`
	Locator         string  `json:"locator"`
	Progress        float64 `json:"progress"`
	DeviceName      string  `json:"deviceName"`
	ClientUpdatedAt string  `json:"clientUpdatedAt,omitempty"`
}

type setFinishedRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial"`
	Finished     bool   `json:"finished"`
	DeviceName   string `json:"deviceName"`
}

type annotationRequest struct {
	RelPath      string  `json:"relPath"`
	DeviceSerial string  `json:"deviceSerial"`
	Kind         string  `json:"kind"`
	StartLocator string  `json:"startLocator"`
	EndLocator   string  `json:"endLocator"`
	Progress     float64 `json:"progress"`
	Excerpt      string  `json:"excerpt"`
	Note         string  `json:"note"`
	Color        string  `json:"color"`
}

type recordTimeRequest struct {
	RelPath      string `json:"relPath"`
	DeviceSerial string `json:"deviceSerial,omitempty"`
	Day          string `json:"day"`
	Seconds      int64  `json:"seconds"`
	Title        string `json:"title,omitempty"`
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

// keeper reports whether a stored book is still there for the caller to
// read, for the listings that leave out the ones that are not.
func (r *router) keeper(c *gin.Context, who caller) func(deviceSerial, relPath string) (bool, error) {
	return func(deviceSerial, relPath string) (bool, error) {
		if !who.readable(deviceSerial, relPath) {
			return false, nil
		}
		return r.exists(c, deviceSerial, relPath)
	}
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
	var clientUpdatedAt *time.Time
	if req.ClientUpdatedAt != "" {
		parsed, err := time.Parse(time.RFC3339, req.ClientUpdatedAt)
		if err != nil {
			return serverutil.BadRequest(errors.New("invalid clientUpdatedAt timestamp"))
		}
		clientUpdatedAt = &parsed
	}
	userID, refusal := r.resolveBook(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := Save(c.Request.Context(), SaveParams{
		Queries:         r.deps.Database.Queries,
		UserID:          userID,
		DeviceSerial:    req.DeviceSerial,
		RelPath:         req.RelPath,
		Locator:         req.Locator,
		Progress:        req.Progress,
		DeviceName:      req.DeviceName,
		ClientUpdatedAt: clientUpdatedAt,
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
	limit := apiutil.ParseLimit(c)
	if limit <= 0 || limit > MaxRecent {
		limit = MaxRecent
	}
	result, err := ListRecent(c.Request.Context(), ListRecentParams{
		Queries: r.deps.Database.Queries,
		UserID:  who.userID,
		Limit:   int(limit),
		Keep:    r.keeper(c, who),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Books)
}

func (r *router) listAnnotations(c *gin.Context) *serverutil.Response {
	deviceSerial, relPath := c.Query("deviceSerial"), c.Query("relPath")
	userID, refusal := r.resolveBook(c, deviceSerial, relPath)
	if refusal != nil {
		return refusal
	}
	result, err := ListAnnotations(c.Request.Context(), ListAnnotationsParams{
		Queries:      r.deps.Database.Queries,
		UserID:       userID,
		DeviceSerial: deviceSerial,
		RelPath:      relPath,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Annotations)
}

func (r *router) listMarkedBooks(c *gin.Context) *serverutil.Response {
	who, resp := r.loadCaller(c)
	if resp != nil {
		return resp
	}
	books, err := ListMarkedBooks(c.Request.Context(), ListMarkedBooksParams{
		Queries: r.deps.Database.Queries,
		UserID:  who.userID,
		Keep:    r.keeper(c, who),
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(books)
}

func (r *router) upsertAnnotation(c *gin.Context) *serverutil.Response {
	var req annotationRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, refusal := r.resolveBook(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := UpsertAnnotation(c.Request.Context(), UpsertAnnotationParams{
		Queries:      r.deps.Database.Queries,
		UserID:       userID,
		ID:           c.Param("id"),
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
		Kind:         req.Kind,
		StartLocator: req.StartLocator,
		EndLocator:   req.EndLocator,
		Progress:     req.Progress,
		Excerpt:      req.Excerpt,
		Note:         req.Note,
		Color:        req.Color,
	})
	switch {
	case errors.Is(err, ErrInvalid):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrAnnotationIDInUse), errors.Is(err, ErrTooManyAnnotations):
		return serverutil.Conflict(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Annotation)
}

func (r *router) deleteAnnotation(c *gin.Context) *serverutil.Response {
	who, resp := r.loadCaller(c)
	if resp != nil {
		return resp
	}
	err := DeleteAnnotation(c.Request.Context(), r.deps.Database.Queries, who.userID, c.Param("id"))
	switch {
	case errors.Is(err, ErrAnnotationNotFound):
		return serverutil.NotFound(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) recordTime(c *gin.Context) *serverutil.Response {
	var req recordTimeRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	userID, refusal := r.resolveBook(c, req.DeviceSerial, req.RelPath)
	if refusal != nil {
		return refusal
	}
	result, err := RecordTime(c.Request.Context(), RecordTimeParams{
		DB:           r.deps.Database.Db,
		UserID:       userID,
		DeviceSerial: req.DeviceSerial,
		RelPath:      req.RelPath,
		Day:          req.Day,
		Seconds:      req.Seconds,
		Title:        req.Title,
	})
	if errors.Is(err, ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Recorded)
}

func (r *router) getStats(c *gin.Context) *serverutil.Response {
	who, resp := r.loadCaller(c)
	if resp != nil {
		return resp
	}
	result, err := GetStats(c.Request.Context(), GetStatsParams{
		Queries:      r.deps.Database.Queries,
		UserID:       who.userID,
		From:         c.Query("from"),
		To:           c.Query("to"),
		CanRead:      who.readable,
		KeepFinished: r.keeper(c, who),
	})
	if errors.Is(err, ErrInvalid) {
		return serverutil.BadRequest(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(result.Stats)
}

func (r *router) clearHistory(c *gin.Context) *serverutil.Response {
	who, resp := r.loadCaller(c)
	if resp != nil {
		return resp
	}
	if err := ClearHistory(c.Request.Context(), r.deps.Database.Queries, who.userID); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

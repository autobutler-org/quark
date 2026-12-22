package books

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// maxCoverRequestBytes bounds the upload of a chosen cover: the picture, at
// most [MaxCoverBytes], and the form around it.
const maxCoverRequestBytes = MaxCoverBytes + 64<<10

var editRouteOps = map[string]serverutil.OperationSpec{
	"GET /books/edits": {
		Summary: "Get a book's details as corrected and as the book gives them",
		Description: "Answers the title, authors, series and series number a book is shown with, any correction applied, and beside them in own what " +
			"the book itself says, read from the file. " +
			"A path that is not a book is a 404. Needs write access on the book.",
		Tags:     []string{"books"},
		Params:   bookParams,
		Response: BookEditJSON{},
		Errors:   []int{400, 403, 404, 500, 503},
	},
	"PUT /books/edits": {
		Summary: "Correct a book's title, authors and series",
		Description: "Stores how a book's details should read, for every account that can see it; the file is never changed. Every field is given as it should read: " +
			"one that matches what the book says is not a correction, and clears one stored before. An empty series is no series, and a seriesIndex of 0 no number. " +
			"The title is required, each field holds at most 512 bytes, and an author named twice is kept once. " +
			"Publishes book_library_changed. Needs write access on the book.",
		Tags:            []string{"books"},
		Request:         bookEditRequest{},
		RequestRequired: true,
		RequestDesc:     "The book, and every field as it should read",
		Response:        BookEditJSON{},
		Errors:          []int{400, 403, 404, 500, 503},
	},
	"DELETE /books/edits": {
		Summary:     "Use a book's own details",
		Description: "Drops every correction to a book, a chosen cover included, so it shows what the book itself says. A book with no correction answers the same. Publishes book_library_changed. Needs write access on the book.",
		Tags:        []string{"books"},
		Params:      bookParams,
		Response:    BookEditJSON{},
		Errors:      []int{400, 403, 404, 500, 503},
	},
	"PUT /books/cover": {
		Summary: "Choose a book's cover",
		Description: "Makes a picture the book's cover for every account that can see it, ahead of any cover the book has (#5229); the file is never changed. " +
			"The picture goes in a part named cover, at most 10 MiB. The Quark decodes it and keeps its own JPEG of it, at most 1,600 pixels on the long side. " +
			"A file that is not a picture is a 415, and one over the size or pixel limit a 413. " +
			"The thumbnail route serves it, and coverVersion names it there. Publishes book_library_changed. Needs write access on the book.",
		Tags:     []string{"books"},
		Params:   append(slices.Clone(bookParams), serverutil.ParamSpec{Name: "cover", In: "formData", Type: "file", Required: true, Description: "The picture"}),
		Response: BookEditJSON{},
		Errors:   []int{400, 403, 404, 413, 415, 500, 503},
	},
	"DELETE /books/cover": {
		Summary:     "Use a book's own cover",
		Description: "Drops the cover someone chose for a book and keeps its other corrections. A book with none answers the same. Publishes book_library_changed. Needs write access on the book.",
		Tags:        []string{"books"},
		Params:      bookParams,
		Response:    BookEditJSON{},
		Errors:      []int{400, 403, 404, 500, 503},
	},
}

func (r *router) editRoutes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/books/edits", r.getEdit),
		serverutil.ApiRoute(http.MethodPut, "/books/edits", r.saveEdit),
		serverutil.ApiRoute(http.MethodDelete, "/books/edits", r.dropEdit),
		serverutil.ApiRoute(http.MethodPut, "/books/cover", r.saveCover),
		serverutil.ApiRoute(http.MethodDelete, "/books/cover", r.dropCover),
	}, editRouteOps)
}

// EditableDetailsJSON is the part of a book's details a person can correct.
type EditableDetailsJSON struct {
	Title   string   `json:"title"`
	Authors []string `json:"authors"`
	// Series is empty for a book in no series.
	Series string `json:"series"`
	// SeriesIndex is the book's number in its series; 0 when it has none.
	SeriesIndex float64 `json:"seriesIndex"`
}

// BookEditJSON is a book's details with any correction applied, beside its
// own.
type BookEditJSON struct {
	EditableDetailsJSON
	// Own is what the book itself says.
	Own EditableDetailsJSON `json:"own"`
	// HasCover and CoverVersion are the book's as in GET /books: a version
	// means someone chose the cover.
	HasCover     bool   `json:"hasCover"`
	CoverVersion string `json:"coverVersion,omitempty"`
}

type bookEditRequest struct {
	BookRefJSON
	EditableDetailsJSON
}

func detailsJSON(d Details) EditableDetailsJSON {
	return EditableDetailsJSON(d)
}

func (r *router) getEdit(c *gin.Context) *serverutil.Response {
	return r.withBook(c, c.Query("serial"), c.Query("path"), false, func(ctx context.Context, book EditParams, _ int64) (BookEdit, error) {
		return GetEdit(ctx, book)
	})
}

func (r *router) saveEdit(c *gin.Context) *serverutil.Response {
	var req bookEditRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	return r.withBook(c, req.DeviceSerial, req.RelPath, true, func(ctx context.Context, book EditParams, userID int64) (BookEdit, error) {
		return SaveEdit(ctx, SaveEditParams{EditParams: book, UserID: userID, Details: Details{
			Title: req.Title, Authors: req.Authors, Series: req.Series, SeriesIndex: req.SeriesIndex,
		}})
	})
}

func (r *router) dropEdit(c *gin.Context) *serverutil.Response {
	return r.withBook(c, c.Query("serial"), c.Query("path"), true, func(ctx context.Context, book EditParams, _ int64) (BookEdit, error) {
		return DropEdit(ctx, book)
	})
}

func (r *router) saveCover(c *gin.Context) *serverutil.Response {
	return r.withBook(c, c.Query("serial"), c.Query("path"), true, func(ctx context.Context, book EditParams, userID int64) (BookEdit, error) {
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxCoverRequestBytes)
		file, header, err := c.Request.FormFile("cover")
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) || (err == nil && header.Size > MaxCoverBytes) {
			return BookEdit{}, ErrCoverTooLarge
		}
		if err != nil {
			return BookEdit{}, fmt.Errorf("%w: a picture is required in the part named cover", ErrInvalidDetails)
		}
		defer func() { _ = file.Close() }()
		jpeg, err := r.deps.EncodeCover(file)
		if err != nil {
			return BookEdit{}, err
		}
		return SaveCover(ctx, book, userID, jpeg)
	})
}

func (r *router) dropCover(c *gin.Context) *serverutil.Response {
	return r.withBook(c, c.Query("serial"), c.Query("path"), true, DropCover)
}

// withBook runs one edit route on a book the caller can write to, holding a
// Decode slot while it reads the file, and says the library changed when
// changes is set.
func (r *router) withBook(
	c *gin.Context, serial, relPath string, changes bool,
	run func(ctx context.Context, book EditParams, userID int64) (BookEdit, error),
) *serverutil.Response {
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return serverutil.BadRequest(errors.New("the book's path is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Write, ErrNoBook); resp != nil {
		return resp
	}
	fsys, err := vfs.FilesFS(r.deps.VFSRegistry, serial)
	if err != nil {
		return serverutil.NotFound(ErrNoDevice)
	}
	release, resp := r.acquireDecode(c)
	if resp != nil {
		return resp
	}
	defer release()
	ctx, cancel := context.WithTimeout(c.Request.Context(), FileTimeout)
	defer cancel()
	edit, err := run(ctx, EditParams{DB: r.deps.Database.Db, FS: fsys, Serial: serial, RelPath: relPath}, access.Principal().UserID)
	switch {
	case errors.Is(err, ErrInvalidDetails):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrCoverTooLarge):
		return serverutil.NewResponse().WithStatusCode(http.StatusRequestEntityTooLarge).WithError(err)
	case errors.Is(err, ErrCoverNotImage):
		return serverutil.NewResponse().WithStatusCode(http.StatusUnsupportedMediaType).WithError(err)
	case errors.Is(err, ErrNoBook):
		return serverutil.NotFound(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	if changes && r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventBookLibraryChanged, DeviceSerial: serial})
	}
	return serverutil.Ok().WithData(BookEditJSON{
		EditableDetailsJSON: detailsJSON(edit.Current), Own: detailsJSON(edit.Own),
		HasCover: edit.Cover.Kind != CoverNone, CoverVersion: edit.Cover.Version(),
	})
}

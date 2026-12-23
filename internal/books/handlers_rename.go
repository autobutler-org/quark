package books

import (
	"context"
	"errors"
	"net/http"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// maxUndoBytes bounds the body of an undo: [MaxRenameBooks] books, each with
// its path and authors.
const maxUndoBytes = 8 << 20

var renameRouteOps = map[string]serverutil.OperationSpec{
	"POST /books/authors/rename": {
		Summary: "Rename an author, or merge two spellings",
		Description: "Corrects every book by one author so it is by another name, for every account that can see it; no file is opened or changed. " +
			"The old name matches without case, as GET /books/authors groups names. A new name the library already has merges the two. " +
			"Each book keeps its other authors and their order. Only the books the caller can write to change, all of them or, on a failure, none; " +
			"leftAlone counts those it can only read. More than 1,000 books to change is a 400. " +
			"before is what each changed book said, for POST /books/authors/rename/undo. Publishes one book_library_changed for each drive.",
		Tags:            []string{"books"},
		Request:         renameAuthorRequest{},
		RequestRequired: true,
		RequestDesc:     "The author's name, and what it should be",
		Response:        AuthorRenameJSON{},
		Errors:          []int{400, 500, 503},
	},
	"POST /books/authors/rename/undo": {
		Summary: "Undo a rename of an author",
		Description: "Puts back who each book was by, from what the rename answered in before, all in one transaction. " +
			"A book the caller cannot write to is left alone, and one that has moved or gone since is passed over. " +
			"The answer is as the rename's. Publishes one book_library_changed for each drive.",
		Tags:            []string{"books"},
		Request:         undoRenameRequest{},
		RequestRequired: true,
		RequestDesc:     "The before of the rename's answer",
		Response:        AuthorRenameJSON{},
		Errors:          []int{400, 500, 503},
	},
}

func (r *router) renameRoutes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodPost, "/books/authors/rename", r.renameAuthor),
		serverutil.ApiRoute(http.MethodPost, "/books/authors/rename/undo", r.undoRenameAuthor),
	}, renameRouteOps)
}

type renameAuthorRequest struct {
	From string `json:"from"`
	To   string `json:"to"`
}

type undoRenameRequest struct {
	Before []BookAuthorsJSON `json:"before"`
}

// BookAuthorsJSON is who one book was by before a rename.
type BookAuthorsJSON struct {
	BookRefJSON
	Authors []string `json:"authors"`
	// AuthorSort is the name the book sorted under.
	AuthorSort string `json:"authorSort"`
	// Corrected is whether authors was a correction, not the book's own.
	Corrected bool `json:"corrected"`
}

// AuthorRenameJSON is what a rename of an author, or its undo, did.
type AuthorRenameJSON struct {
	// Changed is how many books changed.
	Changed int `json:"changed"`
	// LeftAlone is how many books the caller can read but not change.
	LeftAlone int `json:"leftAlone"`
	// Before is what each changed book said.
	Before []BookAuthorsJSON `json:"before"`
}

func (r *router) renameAuthor(c *gin.Context) *serverutil.Response {
	var req renameAuthorRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	return r.withRename(c, func(ctx context.Context, access accessutil.Access) (AuthorRename, *serverutil.Response, error) {
		d, resp := r.drives(ctx)
		if resp != nil {
			return AuthorRename{}, resp, nil
		}
		done, err := RenameAuthor(ctx, RenameAuthorParams{
			DB: r.deps.Database.Db, Access: access, Serials: d.built, From: req.From, To: req.To,
		})
		return done, nil, err
	})
}

func (r *router) undoRenameAuthor(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxUndoBytes)
	var req undoRenameRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	before := make([]BookAuthors, 0, len(req.Before))
	for _, b := range req.Before {
		before = append(before, BookAuthors{BookRef: BookRef{DeviceSerial: b.DeviceSerial, RelPath: b.RelPath}, Authors: b.Authors, AuthorSort: b.AuthorSort, Corrected: b.Corrected})
	}
	return r.withRename(c, func(ctx context.Context, access accessutil.Access) (AuthorRename, *serverutil.Response, error) {
		done, err := UndoRenameAuthor(ctx, UndoRenameParams{DB: r.deps.Database.Db, Access: access, Before: before})
		return done, nil, err
	})
}

// withRename runs a rename or its undo as the caller, says once for each drive
// it changed that the library did, and answers what it did.
func (r *router) withRename(
	c *gin.Context, run func(context.Context, accessutil.Access) (AuthorRename, *serverutil.Response, error),
) *serverutil.Response {
	if r.deps.Database == nil {
		return serverutil.ServiceUnavailable(errors.New("the database is not available"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	done, resp, err := run(c.Request.Context(), access)
	switch {
	case resp != nil:
		return resp
	case errors.Is(err, ErrInvalidDetails), errors.Is(err, ErrTooManyBooks):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	out := AuthorRenameJSON{Changed: len(done.Before), LeftAlone: done.LeftAlone, Before: make([]BookAuthorsJSON, 0, len(done.Before))}
	told := map[string]bool{}
	for _, b := range done.Before {
		out.Before = append(out.Before, BookAuthorsJSON{
			BookRefJSON: BookRefJSON{RelPath: b.RelPath, DeviceSerial: b.DeviceSerial},
			Authors:     b.Authors, AuthorSort: b.AuthorSort, Corrected: b.Corrected,
		})
		if r.deps.EventBus != nil && !told[b.DeviceSerial] {
			told[b.DeviceSerial] = true
			r.deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventBookLibraryChanged, DeviceSerial: b.DeviceSerial})
		}
	}
	return serverutil.Ok().WithData(out)
}

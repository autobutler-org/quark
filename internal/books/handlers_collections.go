package books

import (
	"errors"
	"net/http"
	"strconv"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// collectionParams name the collection a route acts on.
var collectionParams = []serverutil.ParamSpec{
	{Name: "id", In: "path", Type: "integer", Required: true, Description: "The collection's id"},
}

var collectionRouteOps = map[string]serverutil.OperationSpec{
	"GET /books/collections": {
		Summary: "List the caller's book collections",
		Description: "Returns the caller's own collections by name, without case: each one's name, when it was made, how many of its books " +
			"the caller can read, and the first of those added that has a cover. A book the caller can no longer read, or that the " +
			"library has not indexed, stays in the collection and is left out of the count. Another account's collections are never listed.",
		Tags:     []string{"books"},
		Response: []CollectionJSON{},
		Errors:   []int{500},
	},
	"POST /books/collections": {
		Summary: "Create a book collection",
		Description: "Makes an empty collection for the caller. The name is trimmed and holds 1 to 100 characters with no control characters. " +
			"A name another of the caller's collections has, without case, is a 409, as is a collection past the caller's 200th.",
		Tags:            []string{"books"},
		Request:         collectionRequest{},
		RequestRequired: true,
		RequestDesc:     "The collection's name",
		ResponseStatus:  http.StatusCreated,
		Response:        CollectionJSON{},
		Errors:          []int{400, 409, 500},
	},
	"PATCH /books/collections/{id}": {
		Summary:         "Rename a book collection",
		Description:     "Renames one of the caller's collections; the name follows the rules of POST /books/collections. Another account's collection is a 404.",
		Tags:            []string{"books"},
		Params:          collectionParams,
		Request:         collectionRequest{},
		RequestRequired: true,
		RequestDesc:     "The new name",
		Response:        CollectionJSON{},
		Errors:          []int{400, 404, 409, 500},
	},
	"DELETE /books/collections/{id}": {
		Summary:        "Delete a book collection",
		Description:    "Deletes one of the caller's collections. Its books stay where they are. Another account's collection is a 404.",
		Tags:           []string{"books"},
		Params:         collectionParams,
		ResponseStatus: http.StatusNoContent,
		Errors:         []int{404, 500},
	},
	"GET /books/collections/{id}/books": {
		Summary: "List the books in a book collection",
		Description: "Returns the books in one of the caller's collections as GET /books answers them, with the caller's reading state, " +
			"oldest added first. Books the caller can no longer read, and books the library has not indexed, are left out. " +
			"Another account's collection is a 404.",
		Tags:     []string{"books"},
		Params:   collectionParams,
		Response: []BookJSON{},
		Errors:   []int{404, 500},
	},
	"POST /books/collections/{id}/books": {
		Summary: "Add books to a book collection",
		Description: "Puts 1 to 500 books in one of the caller's collections; a book already in it keeps its place. Every book must be a PDF or " +
			"EPUB the caller can read, or the request is a 404 and adds nothing. An add that would take the collection past 1,000 books is a " +
			"409 and adds nothing. Answers the collection with its new count.",
		Tags:            []string{"books"},
		Params:          collectionParams,
		Request:         collectionBooksRequest{},
		RequestRequired: true,
		RequestDesc:     "The books to add",
		Response:        CollectionJSON{},
		Errors:          []int{400, 404, 409, 500},
	},
	"DELETE /books/collections/{id}/books": {
		Summary:         "Remove books from a book collection",
		Description:     "Takes 1 to 500 books out of one of the caller's collections without touching the files. A book not in it is skipped. Answers the collection with its new count.",
		Tags:            []string{"books"},
		Params:          collectionParams,
		Request:         collectionBooksRequest{},
		RequestRequired: true,
		RequestDesc:     "The books to remove",
		Response:        CollectionJSON{},
		Errors:          []int{400, 404, 500},
	},
}

func (r *router) collectionRoutes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/books/collections", r.listCollections),
		serverutil.ApiRoute("POST", "/books/collections", r.createCollection),
		serverutil.ApiRoute("PATCH", "/books/collections/:id", r.renameCollection),
		serverutil.ApiRoute("DELETE", "/books/collections/:id", r.deleteCollection),
		serverutil.ApiRoute("GET", "/books/collections/:id/books", r.listCollectionBooks),
		serverutil.ApiRoute("POST", "/books/collections/:id/books", r.addCollectionBooks),
		serverutil.ApiRoute("DELETE", "/books/collections/:id/books", r.removeCollectionBooks),
	}, collectionRouteOps)
}

// CollectionJSON is one of the caller's book collections.
type CollectionJSON struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
	// CreatedAt is RFC 3339 in UTC.
	CreatedAt string `json:"createdAt"`
	// BookCount is the books in it the caller can read.
	BookCount int `json:"bookCount"`
	// Cover is the first of those added that has a cover; absent when none
	// has.
	Cover *BookRefJSON `json:"cover,omitempty"`
}

type collectionRequest struct {
	Name string `json:"name"`
}

type collectionBooksRequest struct {
	Books []BookRefJSON `json:"books"`
}

func collectionJSON(c Collection) CollectionJSON {
	out := CollectionJSON{ID: c.ID, Name: c.Name, CreatedAt: c.CreatedAt.UTC().Format(time.RFC3339), BookCount: c.BookCount}
	if c.Cover != nil {
		out.Cover = &BookRefJSON{RelPath: c.Cover.RelPath, DeviceSerial: c.Cover.DeviceSerial}
	}
	return out
}

// collectionResponse answers with a collection, or with the failure that
// kept it from being read or changed.
func collectionResponse(c Collection, err error) *serverutil.Response {
	if resp := collectionError(err); resp != nil {
		return resp
	}
	return serverutil.Ok().WithData(collectionJSON(c))
}

// collectionError maps a collection function's error to its response; nil
// for no error.
func collectionError(err error) *serverutil.Response {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, ErrInvalidCollection):
		return serverutil.BadRequest(err)
	case errors.Is(err, ErrCollectionNotFound), errors.Is(err, ErrBookNotFound):
		return serverutil.NotFound(err)
	case errors.Is(err, ErrCollectionNameTaken), errors.Is(err, ErrTooManyCollections), errors.Is(err, ErrTooManyCollectionBooks):
		return serverutil.Conflict(err)
	}
	return serverutil.InternalServerError(err)
}

// collectionID reads the :id path parameter; an id that is not a number
// names no collection.
func collectionID(c *gin.Context) (int64, *serverutil.Response) {
	id, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil {
		return 0, serverutil.NotFound(ErrCollectionNotFound)
	}
	return id, nil
}

func bookRefsFromJSON(list []BookRefJSON) []BookRef {
	out := make([]BookRef, 0, len(list))
	for _, b := range list {
		out = append(out, BookRef{DeviceSerial: b.DeviceSerial, RelPath: b.RelPath})
	}
	return out
}

func (r *router) listCollections(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListCollections(c.Request.Context(), ListCollectionsParams{Queries: r.deps.Database.Queries, Access: access})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	out := make([]CollectionJSON, 0, len(result.Collections))
	for _, collection := range result.Collections {
		out = append(out, collectionJSON(collection))
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) createCollection(c *gin.Context) *serverutil.Response {
	var req collectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := CreateCollection(c.Request.Context(), CreateCollectionParams{
		Queries: r.deps.Database.Queries, UserID: access.Principal().UserID, Name: req.Name,
	})
	if resp := collectionError(err); resp != nil {
		return resp
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(collectionJSON(result.Collection))
}

func (r *router) renameCollection(c *gin.Context) *serverutil.Response {
	id, resp := collectionID(c)
	if resp != nil {
		return resp
	}
	var req collectionRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := RenameCollection(c.Request.Context(), RenameCollectionParams{
		Queries: r.deps.Database.Queries, Access: access, ID: id, Name: req.Name,
	})
	return collectionResponse(result.Collection, err)
}

func (r *router) deleteCollection(c *gin.Context) *serverutil.Response {
	id, resp := collectionID(c)
	if resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := collectionError(DeleteCollection(c.Request.Context(), r.deps.Database.Queries, access.Principal().UserID, id)); resp != nil {
		return resp
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}

func (r *router) listCollectionBooks(c *gin.Context) *serverutil.Response {
	id, resp := collectionID(c)
	if resp != nil {
		return resp
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := ListCollectionBooks(c.Request.Context(), ListCollectionBooksParams{
		Queries: r.deps.Database.Queries, Access: access, ID: id,
	})
	if resp := collectionError(err); resp != nil {
		return resp
	}
	out := make([]BookJSON, 0, len(result.Books))
	for _, b := range result.Books {
		out = append(out, bookJSON(b))
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) addCollectionBooks(c *gin.Context) *serverutil.Response {
	id, resp := collectionID(c)
	if resp != nil {
		return resp
	}
	var req collectionBooksRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := AddCollectionBooks(c.Request.Context(), AddCollectionBooksParams{
		DB: r.deps.Database.Db, Access: access, Registry: r.deps.VFSRegistry, ID: id, Books: bookRefsFromJSON(req.Books),
	})
	return collectionResponse(result.Collection, err)
}

func (r *router) removeCollectionBooks(c *gin.Context) *serverutil.Response {
	id, resp := collectionID(c)
	if resp != nil {
		return resp
	}
	var req collectionBooksRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errors.New("invalid request body"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	result, err := RemoveCollectionBooks(c.Request.Context(), RemoveCollectionBooksParams{
		Queries: r.deps.Database.Queries, Access: access, ID: id, Books: bookRefsFromJSON(req.Books),
	})
	return collectionResponse(result.Collection, err)
}

package books

// cspell:ignore epubutil

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"slices"
	"strconv"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// readDeadline bounds reading one chapter, so a hostile book costs one
// failed request rather than a parser that runs until the client gives up.
const readDeadline = 30 * time.Second

// searchDeadline bounds one page of a search. A scan that reaches it
// answers what it found with a cursor to go on from, so a slow drive
// costs more pages rather than a failed search.
const searchDeadline = 10 * time.Second

// Searching a book is the reader's most expensive request, so each caller
// may start searchRate a second, in bursts of searchBurst: enough to page
// through a common word as fast as a list scrolls.
const (
	searchRate  = 2
	searchBurst = 20
)

var errSearchTooOften = errors.New("you're searching too quickly; wait a moment and try again")

// partSecurityHeaders keep a picture served out of a book a picture: the
// browser takes the content type as given and runs nothing the bytes hold.
var partSecurityHeaders = map[string]string{
	"X-Content-Type-Options":  "nosniff",
	"Content-Security-Policy": "default-src 'none'; sandbox",
}

func (r *router) getManifest(c *gin.Context) *serverutil.Response {
	opened, resp := r.openBook(c)
	if resp != nil {
		return resp
	}
	defer r.closeBook(c, opened)
	return serverutil.Ok().WithData(Manifest(opened.Book))
}

func (r *router) getChapter(c *gin.Context) *serverutil.Response {
	index, err := strconv.Atoi(c.Query("index"))
	if err != nil || index < 0 {
		return serverutil.BadRequest(errors.New("index must be a chapter's place in the spine, from 0"))
	}
	opened, resp := r.openBook(c)
	if resp != nil {
		return resp
	}
	defer r.closeBook(c, opened)
	if refusal := Unreadable(opened.Book); refusal != nil {
		return refusalResponse(refusal)
	}

	ctx, cancel := context.WithTimeout(c.Request.Context(), readDeadline)
	defer cancel()
	_, err = epubutil.WriteChapter(epubutil.ChapterParams{
		Ctx:    ctx,
		Source: opened.Source,
		Size:   opened.Size,
		Book:   opened.Book,
		Spine:  index,
		Out:    streamWriter{c: c, contentType: docreadutil.NDJSONContentType},
	})
	switch {
	case err == nil:
		return nil
	case c.Writer.Written():
		// The status is committed; the missing end line tells the client.
		slog.Warn("books: chapter stream stopped partway", "path", c.Query("path"), "index", index, "err", err)
		return nil
	case errors.Is(err, epubutil.ErrNoChapter):
		return serverutil.NotFound(errors.New("the book has no such chapter"))
	}
	if refusal := refusalFor(err); refusal != nil {
		return refusalResponse(refusal)
	}
	slog.Error("books: reading a chapter failed", "path", c.Query("path"), "index", index, "err", err)
	return serverutil.InternalServerError(err)
}

func (r *router) searchBook(c *gin.Context) *serverutil.Response {
	if _, err := FoldSearchQuery(c.Query("q")); err != nil {
		return serverutil.BadRequest(err)
	}
	key := c.ClientIP()
	if id := apiutil.OptionalCallerID(c); id != 0 {
		key = strconv.FormatInt(id, 10)
	}
	if !r.deps.SearchRateLimiter.Allow(key) {
		c.Header("Retry-After", "1")
		return serverutil.NewResponse().WithStatusCode(http.StatusTooManyRequests).WithError(errSearchTooOften)
	}
	opened, resp := r.openBook(c)
	if resp != nil {
		return resp
	}
	defer r.closeBook(c, opened)
	if refusal := Unreadable(opened.Book); refusal != nil {
		return refusalResponse(refusal)
	}

	ctx, cancel := context.WithTimeout(c.Request.Context(), searchDeadline)
	defer cancel()
	result, err := SearchBook(SearchParams{
		Ctx: ctx, Source: opened.Source, Size: opened.Size, Book: opened.Book,
		Query: c.Query("q"), Cursor: c.Query("cursor"),
	})
	switch {
	case err == nil:
		return serverutil.Ok().WithData(result)
	case errors.Is(err, ErrSearchCursor):
		return serverutil.BadRequest(err)
	case c.Request.Context().Err() != nil:
		// The caller has gone; nobody reads an answer.
		return nil
	case errors.Is(err, context.DeadlineExceeded):
		c.Header("Retry-After", "5")
		return serverutil.ServiceUnavailable(errors.New("the search took too long, please retry"))
	}
	slog.Error("books: searching a book failed", "path", c.Query("path"), "err", err)
	return serverutil.InternalServerError(err)
}

func (r *router) getPart(c *gin.Context) *serverutil.Response {
	part := c.Query("part")
	if part == "" {
		return serverutil.BadRequest(errors.New("part query parameter is required"))
	}
	opened, resp := r.openBook(c)
	if resp != nil {
		return resp
	}
	defer r.closeBook(c, opened)
	img, err := epubutil.OpenImage(epubutil.ImageParams{Source: opened.Source, Size: opened.Size, Book: opened.Book, Part: part})
	if errors.Is(err, epubutil.ErrNoImage) {
		return serverutil.NotFound(errors.New("the book has no such picture"))
	}
	if refusal := refusalFor(err); refusal != nil {
		return refusalResponse(refusal)
	}
	if err != nil {
		slog.Error("books: opening a picture failed", "path", c.Query("path"), "part", part, "err", err)
		return serverutil.InternalServerError(err)
	}
	defer func() { _ = img.Reader.Close() }()
	// The decoding is done; sending the picture holds no Decode slot.
	opened.release()
	// The length is left unset: the zip's declared size is the book's own
	// number, and the read is capped at epubutil.MaxImageBytes whatever it
	// says.
	c.DataFromReader(http.StatusOK, -1, img.Image.MediaType, img.Reader, partSecurityHeaders)
	return nil
}

// openBook checks that the caller may read the EPUB the request's path and
// serial name, takes a Decode slot while the book's package document is
// read, and opens it. A response is returned when the request is refused.
// The Decode slot is held until closeBook.
func (r *router) openBook(c *gin.Context) (openedBook, *serverutil.Response) {
	relPath, serial := c.Query("path"), c.Query("serial")
	if relPath == "" {
		return openedBook{}, serverutil.BadRequest(errors.New("path query parameter is required"))
	}
	fileType := storageutil.DetermineFileTypeFromPath(relPath)
	if fileType != storageutil.FileTypeEpub {
		return openedBook{}, serverutil.BadRequest(errors.New("only an EPUB can be opened in the reader"))
	}
	// An account granted Books but not Files reaches the books Books
	// opens, and nothing else (#4121).
	apps, unrestricted, resp := apiutil.CallerApps(c, r.deps.Database)
	if resp != nil {
		return openedBook{}, resp
	}
	if !unrestricted && !slices.ContainsFunc(apiutil.FileTypeReadApps(fileType), func(app string) bool {
		return slices.Contains(apps, app)
	}) {
		return openedBook{}, serverutil.NotFound(ErrNoBook)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return openedBook{}, resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, ErrNoBook); resp != nil {
		return openedBook{}, resp
	}

	release, busy := r.acquireDecode(c)
	if busy != nil {
		return openedBook{}, busy
	}
	opened, err := OpenEPUB(OpenEPUBParams{Ctx: c.Request.Context(), Registry: r.deps.VFSRegistry, Serial: serial, Path: relPath})
	if err == nil {
		return openedBook{OpenEPUBResult: opened, release: sync.OnceFunc(release)}, nil
	}
	release()
	var refusal *Refusal
	switch {
	case errors.Is(err, ErrNoDevice), errors.Is(err, ErrNoBook):
		return openedBook{}, serverutil.NotFound(err)
	case errors.As(err, &refusal):
		return openedBook{}, refusalResponse(refusal)
	}
	slog.Error("books: opening a book failed", "path", relPath, "err", err)
	return openedBook{}, serverutil.InternalServerError(err)
}

// openedBook is a book a request opened and the Decode slot it holds.
type openedBook struct {
	OpenEPUBResult
	// release gives the Decode slot back; a second call does nothing.
	release func()
}

func (r *router) closeBook(c *gin.Context, b openedBook) {
	b.release()
	if err := b.Close(); err != nil {
		slog.Warn("books: closing a book failed", "path", c.Query("path"), "err", err)
	}
}

// acquireDecode takes an IO semaphore Decode slot, as a document preview
// does, so a burst of opens queues rather than stacking parsers. It answers
// 503 when no slot frees up in time.
func (r *router) acquireDecode(c *gin.Context) (release func(), busy *serverutil.Response) {
	sem := r.deps.IOSemaphore.For(iosemutil.Decode)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		slog.Warn("books: IO semaphore timed out", "path", c.Query("path"), "available", sem.Available(), "cap", sem.Cap())
		c.Header("Retry-After", "5")
		return nil, serverutil.ServiceUnavailable(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

// refusalResponse answers a book the reader cannot show with 422, the
// sentence to show and the code to switch on.
func refusalResponse(refusal *Refusal) *serverutil.Response {
	return serverutil.NewResponse().WithStatusCode(refusal.HTTPStatus()).
		WithData(RefusalJSON{Error: refusal.Error(), Code: refusal.Code})
}

// streamWriter writes a streamed response, setting its Content-Type only
// when the first byte goes out, so a chapter that fails before then answers
// with an ordinary JSON error instead.
type streamWriter struct {
	c           *gin.Context
	contentType string
}

func (w streamWriter) Write(p []byte) (int, error) {
	if !w.c.Writer.Written() {
		w.c.Header("Content-Type", w.contentType)
		w.c.Header("X-Content-Type-Options", "nosniff")
	}
	return w.c.Writer.Write(p)
}

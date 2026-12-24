package books

// cspell:ignore sandboxing

import (
	"context"
	"database/sql"
	"errors"
	"io"
	"maps"
	"net/http"
	"path"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Deps holds the dependencies required by the /api/v0/books router.
type Deps struct {
	Database *db.DatabaseSqlc
	// EventBus hears book_library_changed when a book's details are
	// corrected; nil skips it.
	EventBus  *eventbus.Bus
	FileIndex *indexutil.FileIndex
	// EncodeCover decodes a picture someone chose as a cover and encodes it
	// as the JPEG to keep (photos.EncodeBookCover, which this package cannot
	// import). It answers [ErrCoverTooLarge] and [ErrCoverNotImage].
	EncodeCover func(io.ReadSeeker) ([]byte, error)
	// IOSemaphore bounds reading a book's package document and chapters;
	// they take the Decode class, as document previews do.
	IOSemaphore *iosemutil.Semaphore
	// SearchRateLimiter bounds how often each caller searches inside a
	// book; NewRouter makes one when it is nil.
	SearchRateLimiter *ratelimitutil.Limiter
	// LookupRateLimiter bounds per-account dictionary lookups; NewRouter
	// makes one when it is nil.
	LookupRateLimiter *ratelimitutil.Limiter
	// Dictionaries serves local .qdict word lookups and installed-pack
	// listings; NewRouter uses the default data-dir source when nil.
	Dictionaries *BookLookupPackSource
	// ComicCache holds extracted pages for sequential comic archives
	// (.cbr, .cb7, .cbt); NewRouter makes a default bounded cache when nil.
	ComicCache  *ComicCache
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

// NewRouter serves /books: the library listing and its authors and series,
// the reader's routes into one book, corrections to a book's details (#5228),
// and each account's own collections (#4894).
func NewRouter(deps Deps) serverutil.Router {
	if deps.SearchRateLimiter == nil {
		deps.SearchRateLimiter = ratelimitutil.NewWithRate(searchRate, searchBurst)
	}
	if deps.LookupRateLimiter == nil {
		deps.LookupRateLimiter = ratelimitutil.NewWithRate(lookupRate, lookupBurst)
	}
	if deps.Dictionaries == nil {
		deps.Dictionaries = NewBookLookupPackSource()
	}
	if deps.ComicCache == nil {
		deps.ComicCache = NewDefaultComicCache()
	}
	return &router{deps: deps}
}

// NextCursorHeader carries the cursor of the next page of GET /books. The body
// stays a bare array so a client that does not page keeps working.
const NextCursorHeader = "X-Quark-Next-Cursor"

var routeOps = map[string]serverutil.OperationSpec{
	"GET /books": {
		Summary: "List books",
		Description: "Lists the PDF, EPUB, FB2, Kindle (MOBI, AZW3, AZW), comic (CBZ, CBR, CB7, CBT), and audiobook books on every managed drive that the caller can read, with each book's title, authors, series, format, " +
			"whether it has a cover, and the caller's own reading or listening state. deviceSerial is empty for the internal drive. " +
			"With limit, the response carries the next page's cursor in the " + NextCursorHeader + " header, absent on the last page; " +
			"without limit every book comes on one page. " +
			"A drive whose library is still being built for the first time lists its books by file name on the first page, " +
			"titled from the file name, unsorted against the rest and only when status is empty or unread.",
		Tags: []string{"books"},
		Params: []serverutil.ParamSpec{
			{Name: "sort", In: "query", Enum: []string{string(SortRecent), string(SortTitle), string(SortAuthor), string(SortAdded)}, Description: "recent is last read, then newest added; added is newest first. title when absent"},
			{Name: "q", In: "query", Description: "Keeps books whose title, authors or series contain this, without case"},
			{Name: "status", In: "query", Enum: []string{string(StatusUnread), string(StatusReading), string(StatusFinished)}, Description: "Keeps books in this reading state for the caller"},
			{Name: "format", In: "query", Enum: []string{string(FormatEPUB), string(FormatFB2), string(FormatPDF), string(FormatCBZ), string(FormatCBR), string(FormatCB7), string(FormatCBT), string(FormatComic), string(FormatMOBI), string(FormatAZW3), string(FormatAudiobook)}, Description: "Keeps books of this format (comic matches cbz, cbr, cb7, and cbt)"},
			{Name: "limit", In: "query", Type: "integer", Description: "Most books on the page, 1 to 500. Every book when absent"},
			{Name: "cursor", In: "query", Description: "The " + NextCursorHeader + " of the page before, with the same sort"},
		},
		Response: []BookJSON{},
		Errors:   []int{400, 500},
	},
	"GET /books/authors": {
		Summary:     "List book authors",
		Description: "Lists each author with a book the caller can read: the name, how many of those books are theirs, and one of them with a cover to show. Names that differ only in case are one author.",
		Tags:        []string{"books"},
		Response:    []GroupJSON{},
		Errors:      []int{500},
	},
	"GET /books/series": {
		Summary:     "List book series",
		Description: "Lists each series with a book the caller can read: the name, how many of those books are in it, and one of them with a cover to show. Names that differ only in case are one series.",
		Tags:        []string{"books"},
		Response:    []GroupJSON{},
		Errors:      []int{500},
	},
	"GET /books/details": {
		Summary: "Get what a book says about itself",
		Description: "Answers what the library index read from one book past the listing: its language, publisher, publication date, " +
			"description as plain text with any markup removed and paragraphs apart by a blank line, and a PDF's page count; " +
			"and when the caller started and finished it, RFC 3339, absent when they have not; and in canEdit whether they can correct its details. " +
			"A field the book does not give is absent. A book the index has not read yet, or the caller cannot read, is a 404. " +
			"Needs read access on the book.",
		Tags: []string{"books"},
		Params: []serverutil.ParamSpec{
			{Name: "path", In: "query", Required: true, Description: "The book's files-relative path"},
			{Name: "serial", In: "query", Description: "The drive's serial; empty for the internal drive"},
		},
		Response: BookDetailsJSON{},
		Errors:   []int{400, 404, 500},
	},
	"GET /books/manifest": {
		Summary: "Get a book's manifest",
		Description: "Answers what an EPUB, FB2, or plain-text (.txt) book says about itself and how it reads, short of its text: its metadata, table of contents, " +
			"its spine (the reading order) with each part's size, its layout, and its cover picture's part. " +
			"A protected or fixed-layout book still answers, with unreadable naming why the reader cannot show its chapters: " +
			"code protected or fixedLayout. A file that is not a readable book is a 422 whose code is malformed or tooLarge. " +
			"A drive that is not plugged in is a 404 storage device not found. Needs read access on the book.",
		Tags:     []string{"books"},
		Params:   bookParams,
		Response: ManifestJSON{},
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a book the reader can open", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 500, 503},
	},
	"GET /books/chapter": {
		Summary: "Stream a book chapter",
		Description: "Streams one chapter of an EPUB, FB2, or plain-text (.txt) book's spine as NDJSON, one document block per line, as GET /previews/document does: " +
			"a meta line, the blocks, then an end line, always last; a stream without one was cut off. " +
			"A picture block names its part for GET /books/part. Nothing the book holds is executed or fetched. " +
			"A protected or fixed-layout book is a 422 whose code is protected or fixedLayout, as is a book that is not readable " +
			"(malformed or tooLarge). An index past the spine is a 404. Needs read access on the book.",
		Tags: []string{"books"},
		Params: append(append([]serverutil.ParamSpec{}, bookParams...),
			serverutil.ParamSpec{Name: "index", In: "query", Type: "integer", Required: true, Description: "The chapter's index in the manifest's spine, from 0"}),
		ResponseDesc: "NDJSON block stream",
		Response:     "",
		ResponseType: docreadutil.NDJSONContentType,
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a book the reader can show", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 500, 503},
	},
	"GET /books/part": {
		Summary: "Get a picture from inside a book",
		Description: "Streams one picture an EPUB or FB2 holds as a PNG, JPEG, GIF or WebP, with that content type, nosniff, " +
			"and a sandboxing Content-Security-Policy. Anything else the book holds, an SVG, a stylesheet, a chapter, is a 404: " +
			"this is not a way into the container. A picture past 32 MiB, or the pictures of a protected book, are a 422 with the code. " +
			"Needs read access on the book.",
		Tags: []string{"books"},
		Params: append(append([]serverutil.ParamSpec{}, bookParams...),
			serverutil.ParamSpec{Name: "part", In: "query", Required: true, Description: "The picture's part in the book, as the manifest's cover or a chapter's picture block names it"}),
		ResponseDesc: "Picture content",
		ResponseType: "image/png",
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a book the reader can show", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 500, 503},
	},
	"GET /books/search": {
		Summary: "Search inside a book",
		Description: "Finds every place a phrase occurs in an EPUB, FB2, or plain-text (.txt) book's chapters, in reading order, ignoring case, accents and how white space is spelled. " +
			"It reads the chapters as GET /books/chapter streams them, so it finds what the reader shows; table cells and picture captions are not searched. " +
			"Each hit carries its locator (spine index, block of that chapter's stream counted from 0 without the meta and end lines, " +
			"and offset into the block's runs' text), its length, the title of the chapter it falls under, and a snippet with the match's offsets inside it. " +
			"Offsets and lengths count Unicode code points. A page holds at most 200 hits; nextCursor continues it, and is absent once the whole book is searched. " +
			"A page can hold fewer than 200 hits and still carry a cursor, when the request's bound on what it reads ran out first. " +
			"A query is 2 to 100 characters. Searching too often is a 429 with Retry-After. " +
			"A protected or fixed-layout book is a 422 with the code, as for GET /books/chapter. Needs read access on the book.",
		Tags: []string{"books"},
		Params: append(append([]serverutil.ParamSpec{}, bookParams...),
			serverutil.ParamSpec{Name: "q", In: "query", Required: true, Description: "The phrase to find, 2 to 100 characters"},
			serverutil.ParamSpec{Name: "cursor", In: "query", Description: "The nextCursor of the page before"}),
		Response: SearchResult{},
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a book the reader can show", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 429, 500, 503},
	},
	"GET /books/comic": {
		Summary: "Get a comic's manifest",
		Description: "Answers a comic archive's (CBZ, CBR, CB7, or CBT) ComicInfo.xml metadata, its natural-ordered raster image pages (skipping non-image entries), " +
			"and whether it reads right to left (Manga). Sequential archives (.cbr, .cb7, .cbt) are extracted once into a bounded on-disk LRU cache. " +
			"A password-locked archive is a 422 whose code is protected; a file that is not a readable comic or trips archive safety limits is a 422 whose code " +
			"is malformed or tooLarge. A drive that is not plugged in is a 404 storage device not found. Needs read access on the comic.",
		Tags:     []string{"books"},
		Params:   comicParams,
		Response: ComicManifestJSON{},
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a comic the reader can open", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 500, 503},
	},
	"GET /books/comic/page": {
		Summary: "Stream a page image from a comic",
		Description: "Streams one raster image page (JPEG, PNG, GIF or WebP) of a comic archive (CBZ, CBR, CB7, or CBT) by its 0-based natural-order index, with that content type, " +
			"nosniff, and a sandboxing Content-Security-Policy. CBZ pages stream in place; CBR, CB7, and CBT pages stream from the bounded on-disk LRU cache. " +
			"Password-locked archives return 422 with code protected, and entries past archive safety limits return 422. An index past the page list is a 404. Needs read access on the comic.",
		Tags: []string{"books"},
		Params: append(append([]serverutil.ParamSpec{}, comicParams...),
			serverutil.ParamSpec{Name: "index", In: "query", Type: "integer", Required: true, Description: "The page's 0-based index in the comic's natural page order"}),
		ResponseDesc: "Comic page image content",
		ResponseType: "image/jpeg",
		Responses: []serverutil.ResponseSpec{
			{Status: http.StatusUnprocessableEntity, Description: "Not a comic page the reader can serve", Body: RefusalJSON{}},
		},
		Errors: []int{400, 404, 500, 503},
	},
}

// bookParams name the book the reader routes read.
var bookParams = []serverutil.ParamSpec{
	{Name: "path", In: "query", Required: true, Description: "The book's files-relative path"},
	{Name: "serial", In: "query", Description: "The drive's serial; empty for the internal drive"},
}

// comicParams name the comic archive the comic reader routes read.
var comicParams = []serverutil.ParamSpec{
	{Name: "path", In: "query", Required: true, Description: "The comic's files-relative path (.cbz, .cbr, .cb7, or .cbt)"},
	{Name: "serial", In: "query", Description: "The drive's serial; empty for the internal drive"},
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return slices.Concat(serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/books", r.listBooks),
		serverutil.ApiRoute("GET", "/books/authors", r.listAuthors),
		serverutil.ApiRoute("GET", "/books/series", r.listSeries),
		serverutil.ApiRoute("GET", "/books/details", r.getDetails),
		serverutil.ApiRoute("GET", "/books/manifest", r.getManifest),
		serverutil.ApiRoute("GET", "/books/chapter", r.getChapter),
		serverutil.ApiRoute("GET", "/books/part", r.getPart),
		serverutil.ApiRoute("GET", "/books/search", r.searchBook),
		serverutil.ApiRoute("GET", "/books/comic", r.getComic),
		serverutil.ApiRoute("GET", "/books/comic/page", r.getComicPage),
	}, routeOps), r.editRoutes(), r.renameRoutes(), r.collectionRoutes(), r.lookupRoutes())
}

// BookJSON is one book in GET /books.
type BookJSON struct {
	RelPath  string `json:"relPath"`
	FileName string `json:"fileName"`
	Size     int64  `json:"size"`
	Type     string `json:"type"`
	MTime    int64  `json:"mtime"`
	// DeviceSerial is the drive the book is on. Empty for the internal drive.
	DeviceSerial string   `json:"deviceSerial"`
	Title        string   `json:"title"`
	Authors      []string `json:"authors"`
	Series       string   `json:"series"`
	// SeriesIndex is the book's number in its series; 0 when it has none.
	SeriesIndex float64 `json:"seriesIndex"`
	// Format is epub, fb2, pdf, cbz, cbr, cb7, cbt, mobi, azw3, or audiobook.
	Format   string `json:"format"`
	HasCover bool   `json:"hasCover"`
	// CoverVersion names a cover someone chose (#5229), for the v of its
	// thumbnail's address; absent for the book's own cover.
	CoverVersion string `json:"coverVersion,omitempty"`
	// Progress is the caller's, 0 to 1.
	Progress float64 `json:"progress"`
	Finished bool    `json:"finished"`
	// LastRead is when the caller last saved a place in the book, RFC 3339;
	// absent when the book is unread.
	LastRead string `json:"lastRead,omitempty"`
}

// BookDetailsJSON is GET /books/details: what the About this book sheet
// shows past the listing (#4896). Every field is absent when unknown.
type BookDetailsJSON struct {
	Language  string `json:"language,omitempty"`
	Publisher string `json:"publisher,omitempty"`
	// Published is the publication date as the book writes it: "2001" or
	// "2001-05-17".
	Published string `json:"published,omitempty"`
	// Description is plain text; paragraphs are apart by a blank line.
	Description string `json:"description,omitempty"`
	// PageCount is a PDF's page count.
	PageCount int64 `json:"pageCount,omitempty"`
	// StartedAt and FinishedAt are when the caller started and finished the
	// book, RFC 3339.
	StartedAt  string `json:"startedAt,omitempty"`
	FinishedAt string `json:"finishedAt,omitempty"`
	// CanEdit is whether the caller can correct the book's details: they
	// can write to it.
	CanEdit bool `json:"canEdit"`
}

// BookRefJSON names one book file.
type BookRefJSON struct {
	RelPath string `json:"relPath"`
	// DeviceSerial is empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
}

// CoverRefJSON names the book whose cover stands for a group or a collection.
type CoverRefJSON struct {
	BookRefJSON
	// CoverVersion is the book's, as in GET /books.
	CoverVersion string `json:"coverVersion,omitempty"`
}

func coverRefJSON(ref *CoverRef) *CoverRefJSON {
	if ref == nil {
		return nil
	}
	return &CoverRefJSON{BookRefJSON: BookRefJSON{RelPath: ref.RelPath, DeviceSerial: ref.DeviceSerial}, CoverVersion: ref.Version}
}

// GroupJSON is one author or series.
type GroupJSON struct {
	Name      string `json:"name"`
	BookCount int    `json:"bookCount"`
	// Cover is a book of the group that has a cover; absent when none has.
	Cover *CoverRefJSON `json:"cover,omitempty"`
}

func (r *router) listBooks(c *gin.Context) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	params := ListLibraryParams{
		Access: access,
		Query:  c.Query("q"),
		Format: Format(c.Query("format")),
		Status: Status(c.Query("status")),
		Sort:   Sort(c.Query("sort")),
		Cursor: c.Query("cursor"),
	}
	switch params.Format {
	case "", FormatEPUB, FormatFB2, FormatPDF, FormatCBZ, FormatCBR, FormatCB7, FormatCBT, FormatComic, FormatMOBI, FormatAZW3, FormatAudiobook:
	default:
		return serverutil.BadRequest(errors.New("format must be epub, fb2, pdf, cbz, cbr, cb7, cbt, comic, mobi, azw3, or audiobook"))
	}
	if raw := c.Query("limit"); raw != "" {
		limit, err := strconv.Atoi(raw)
		if err != nil || limit < 1 || limit > MaxLimit {
			return serverutil.BadRequest(errors.New("limit must be 1 to 500"))
		}
		params.Limit = limit
	}
	d, resp := r.drives(ctx)
	if resp != nil {
		return resp
	}

	result := ListLibraryResult{Books: []LibraryBook{}}
	if r.deps.Database != nil {
		params.DB = r.deps.Database.Db
		params.Serials = d.built
		var err error
		result, err = ListLibrary(ctx, params)
		switch {
		case errors.Is(err, ErrInvalidSort), errors.Is(err, ErrInvalidStatus), errors.Is(err, ErrInvalidCursor):
			return serverutil.BadRequest(err)
		case err != nil:
			return serverutil.InternalServerError(err)
		}
	}
	out := make([]BookJSON, 0, len(result.Books))
	for _, b := range result.Books {
		out = append(out, bookJSON(b))
	}
	if params.Cursor == "" && (params.Status == "" || params.Status == StatusUnread) {
		found, err := r.booksByFile(ctx, access, d, params)
		if err != nil {
			return serverutil.InternalServerError(err)
		}
		out = append(out, found...)
	}
	if result.NextCursor != "" {
		c.Header(NextCursorHeader, result.NextCursor)
	}
	return serverutil.Ok().WithData(out)
}

// drives is every managed drive, split by whether its library is built.
type drives struct {
	namespaces map[string]vfs.VFS
	// built are the serials whose first backfill has finished.
	built []string
	// pending are the rest, every drive when there is no database.
	pending []string
}

func (r *router) drives(ctx context.Context) (drives, *serverutil.Response) {
	// The internal drive answers to the empty serial (#2647, #3712). A
	// server with no internal namespace is misconfigured.
	d := drives{namespaces: vfs.FilesNamespaces(r.deps.VFSRegistry)}
	if _, ok := d.namespaces[""]; !ok {
		return drives{}, serverutil.InternalServerError(nil)
	}
	for _, serial := range slices.Sorted(maps.Keys(d.namespaces)) {
		done := false
		if r.deps.Database != nil {
			var err error
			if done, err = Backfilled(ctx, r.deps.Database.Db, serial); err != nil {
				return drives{}, serverutil.InternalServerError(err)
			}
		}
		if done {
			d.built = append(d.built, serial)
		} else {
			d.pending = append(d.pending, serial)
		}
	}
	return d, nil
}

// booksByFile finds the books on the pending drives by their files,
// titled from their file names, so Books is not empty while a drive's first
// backfill runs. They carry no reading state.
func (r *router) booksByFile(ctx context.Context, access accessutil.Access, d drives, params ListLibraryParams) ([]BookJSON, error) {
	out := []BookJSON{}
	query := strings.ToLower(params.Query)
	for _, serial := range d.pending {
		found, err := FindBooks(ctx, FindBooksParams{FS: d.namespaces[serial], Index: r.deps.FileIndex, Serial: serial})
		if err != nil {
			return nil, err
		}
		for _, book := range found.Books {
			title := bookStem(book.Name)
			fileType := storageutil.DetermineFileTypeFromPath(book.Name)
			format := formatForPath(book.Path)
			if format == "" {
				continue
			}
			formatMatch := params.Format == "" || params.Format == format || (params.Format == FormatComic && format.IsComic())
			if !strings.Contains(strings.ToLower(title), query) || !formatMatch ||
				!access.Check(serial, book.Path, accessutil.Read).Readable {
				continue
			}
			out = append(out, BookJSON{
				RelPath:      book.Path,
				FileName:     book.Name,
				Size:         book.Size,
				MTime:        book.ModTime.Unix(),
				Type:         string(fileType),
				DeviceSerial: serial,
				Title:        title,
				Authors:      []string{},
				Format:       string(format),
			})
		}
	}
	return out, nil
}

func bookJSON(b LibraryBook) BookJSON {
	fileType := storageutil.DetermineFileTypeFromPath(b.RelPath)
	if b.Format == FormatAudiobook && !audiobookutil.IsAudioFile(b.RelPath) {
		fileType = storageutil.FileTypeFolder
	}
	out := BookJSON{
		RelPath:      b.RelPath,
		FileName:     path.Base(b.RelPath),
		Size:         b.Size,
		Type:         string(fileType),
		MTime:        b.ModTime.Unix(),
		DeviceSerial: b.DeviceSerial,
		Title:        b.Title,
		Authors:      b.Authors,
		Series:       b.Series,
		SeriesIndex:  b.SeriesIndex,
		Format:       string(b.Format),
		HasCover:     b.Cover.Kind != CoverNone,
		CoverVersion: b.Cover.Version(),
		Progress:     b.Progress,
		Finished:     b.Finished,
	}
	if out.Authors == nil {
		out.Authors = []string{}
	}
	if !b.LastRead.IsZero() {
		out.LastRead = b.LastRead.Format(time.RFC3339)
	}
	return out
}

func (r *router) getDetails(c *gin.Context) *serverutil.Response {
	relPath, serial := strings.Trim(c.Query("path"), "/"), c.Query("serial")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("path query parameter is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := apiutil.CheckAccess(access, serial, relPath, accessutil.Read, ErrNoBook); resp != nil {
		return resp
	}
	if r.deps.Database == nil {
		return serverutil.NotFound(ErrNoBook)
	}
	row, err := r.deps.Database.Queries.GetBookDetails(c.Request.Context(), db.GetBookDetailsParams{
		UserID: access.Principal().UserID, DeviceSerial: serial, RelPath: relPath,
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return serverutil.NotFound(ErrNoBook)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	out := BookDetailsJSON{
		Language: row.Language, Publisher: row.Publisher, Published: row.Published,
		Description: row.Description, PageCount: row.PageCount,
		CanEdit: access.Check(serial, relPath, accessutil.Write).Allowed,
	}
	if row.StartedAt.Valid {
		out.StartedAt = row.StartedAt.Time.UTC().Format(time.RFC3339)
	} else if row.PlaybackStartedAt.Valid {
		out.StartedAt = row.PlaybackStartedAt.Time.UTC().Format(time.RFC3339)
	}
	if row.FinishedAt.Valid {
		out.FinishedAt = row.FinishedAt.Time.UTC().Format(time.RFC3339)
	} else if row.PlaybackFinishedAt.Valid {
		out.FinishedAt = row.PlaybackFinishedAt.Time.UTC().Format(time.RFC3339)
	}
	return serverutil.Ok().WithData(out)
}

func (r *router) listAuthors(c *gin.Context) *serverutil.Response {
	return r.listGroups(c, ListAuthors)
}

func (r *router) listSeries(c *gin.Context) *serverutil.Response {
	return r.listGroups(c, ListSeries)
}

// listGroups answers an aggregate over the drives whose library is built. A
// drive still on its first backfill has no authors or series yet.
func (r *router) listGroups(c *gin.Context, list func(context.Context, GroupsParams) ([]Group, error)) *serverutil.Response {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	ctx := c.Request.Context()
	d, resp := r.drives(ctx)
	if resp != nil {
		return resp
	}
	out := []GroupJSON{}
	if r.deps.Database == nil {
		return serverutil.Ok().WithData(out)
	}
	groups, err := list(ctx, GroupsParams{
		DB:      r.deps.Database.Db,
		Access:  access,
		Serials: d.built,
	})
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	for _, g := range groups {
		out = append(out, GroupJSON{Name: g.Name, BookCount: g.BookCount, Cover: coverRefJSON(g.Cover)})
	}
	return serverutil.Ok().WithData(out)
}

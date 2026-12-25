package opds

// cspell:ignore mobipocket fictionbook comicbook

import (
	"context"
	"encoding/base64"
	"errors"
	"maps"
	"path"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// FormatBucket describes one format navigation group shown under /opds/formats.
type FormatBucket struct {
	Slug   string
	Title  string
	Format books.Format
}

// formatBuckets defines the fixed format navigation entries in OPDS 1.2 order.
var formatBuckets = []FormatBucket{
	{Slug: "epub", Title: "EPUB", Format: books.FormatEPUB},
	{Slug: "pdf", Title: "PDF", Format: books.FormatPDF},
	{Slug: "comic", Title: "Comics", Format: books.FormatComic},
	{Slug: "kindle", Title: "Kindle", Format: books.FormatKindle},
	{Slug: "fb2", Title: "FictionBook", Format: books.FormatFB2},
}

// FormatBucketBySlug returns the format bucket matching slug, if supported.
func FormatBucketBySlug(slug string) (FormatBucket, bool) {
	s := strings.ToLower(strings.TrimSpace(slug))
	for _, b := range formatBuckets {
		if b.Slug == s {
			return b, true
		}
	}
	return FormatBucket{}, false
}

// MIMETypeForBook returns the OPDS 1.2 acquisition MIME type and HTTP
// Content-Type for a book's format and path.
func MIMETypeForBook(format books.Format, relPath string) string {
	switch format {
	case books.FormatEPUB:
		return "application/epub+zip"
	case books.FormatPDF:
		return "application/pdf"
	case books.FormatFB2:
		lower := strings.ToLower(relPath)
		if strings.HasSuffix(lower, ".fbz") || strings.HasSuffix(lower, ".fb2.zip") {
			return "application/x-zip-compressed-fb2"
		}
		return "application/x-fictionbook+xml"
	case books.FormatMOBI:
		return "application/x-mobipocket-ebook"
	case books.FormatAZW3:
		return "application/vnd.amazon.mobi8-ebook"
	case books.FormatCBZ:
		return "application/vnd.comicbook+zip"
	case books.FormatCBR:
		return "application/vnd.comicbook-rar"
	case books.FormatCB7:
		return "application/x-cb7"
	case books.FormatCBT:
		return "application/x-cbt"
	default:
		return "application/octet-stream"
	}
}

// CatalogService is the protocol-neutral book catalog layer shared by the
// OPDS 1.2 Atom and OPDS 2.0 JSON renderers. Every method enforces
// accessutil.Access and omits audiobooks.
type CatalogService struct {
	database *db.DatabaseSqlc
	registry vfs.Registry
}

// NewCatalogService constructs a CatalogService over database and registry.
func NewCatalogService(database *db.DatabaseSqlc, registry vfs.Registry) *CatalogService {
	return &CatalogService{database: database, registry: registry}
}

// BuiltSerials returns every mounted drive serial whose book_library backfill
// has completed, sorted deterministically.
func (s *CatalogService) BuiltSerials(ctx context.Context) ([]string, error) {
	namespaces := vfs.FilesNamespaces(s.registry)
	var built []string
	for _, serial := range slices.Sorted(maps.Keys(namespaces)) {
		done, err := books.Backfilled(ctx, s.database.Db, serial)
		if err != nil {
			return nil, err
		}
		if done {
			built = append(built, serial)
		}
	}
	return built, nil
}

// PageResult is a page of books along with whether the library has finished
// backfilling at least one drive.
type PageResult struct {
	Books      []books.LibraryBook
	NextCursor string
	Indexing   bool
	// Total is the exact total item count when known without scanning extra
	// pages, or nil when unknown.
	Total *int
}

// GroupPageResult is a bounded page of author or series groups.
type GroupPageResult struct {
	Groups     []books.Group
	NextCursor string
	Indexing   bool
	Total      *int
}

// CollectionPageResult is a bounded page of caller-owned collections.
type CollectionPageResult struct {
	Collections []books.Collection
	NextCursor  string
	Total       *int
}

func encodeOffsetCursor(offset int) string {
	return base64.RawURLEncoding.EncodeToString([]byte("o:" + strconv.Itoa(offset)))
}

func decodeOffsetCursor(cursor string) (int, error) {
	if cursor == "" {
		return 0, nil
	}
	raw, err := base64.RawURLEncoding.DecodeString(cursor)
	if err != nil {
		return 0, books.ErrInvalidCursor
	}
	text := string(raw)
	if !strings.HasPrefix(text, "o:") {
		return 0, books.ErrInvalidCursor
	}
	offset, err := strconv.Atoi(strings.TrimPrefix(text, "o:"))
	if err != nil || offset <= 0 {
		return 0, books.ErrInvalidCursor
	}
	return offset, nil
}

func paginateSlice[T any](items []T, cursor string, limit int) ([]T, string, error) {
	offset, err := decodeOffsetCursor(cursor)
	if err != nil {
		return nil, "", err
	}
	if limit <= 0 {
		limit = defaultPageSize
	}
	if offset >= len(items) {
		return []T{}, "", nil
	}
	end := min(offset+limit, len(items))
	var next string
	if end < len(items) {
		next = encodeOffsetCursor(end)
	}
	return items[offset:end], next, nil
}

func (s *CatalogService) listPage(ctx context.Context, access accessutil.Access, params books.ListLibraryParams) (PageResult, error) {
	built, err := s.BuiltSerials(ctx)
	if err != nil {
		return PageResult{}, err
	}
	if len(built) == 0 {
		return PageResult{Books: []books.LibraryBook{}, Indexing: true}, nil
	}
	params.DB = s.database.Db
	params.Access = access
	params.Serials = built
	params.ExcludeAudiobooks = true
	if params.Limit <= 0 {
		params.Limit = defaultPageSize
	}
	res, err := books.ListLibrary(ctx, params)
	if err != nil {
		return PageResult{}, err
	}
	var total *int
	if params.Cursor == "" && res.NextCursor == "" {
		n := len(res.Books)
		total = &n
	}
	return PageResult{Books: res.Books, NextCursor: res.NextCursor, Total: total}, nil
}

// ContinueReading returns books the caller has started and not finished, most
// recently read first.
func (s *CatalogService) ContinueReading(ctx context.Context, access accessutil.Access, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Status: books.StatusReading,
		Sort:   books.SortRecent,
		Cursor: cursor,
	})
}

// RecentlyAdded returns books newest-indexed first.
func (s *CatalogService) RecentlyAdded(ctx context.Context, access accessutil.Access, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Sort:   books.SortAdded,
		Cursor: cursor,
	})
}

// AllBooks returns every readable non-audiobook book sorted by title.
func (s *CatalogService) AllBooks(ctx context.Context, access accessutil.Access, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Sort:   books.SortTitle,
		Cursor: cursor,
	})
}

// BooksByAuthor returns books matching author exactly (case-insensitive),
// sorted by title.
func (s *CatalogService) BooksByAuthor(ctx context.Context, access accessutil.Access, author, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Author: author,
		Sort:   books.SortTitle,
		Cursor: cursor,
	})
}

// BooksBySeries returns books matching series exactly (case-insensitive),
// ordered by series_index ascending then title.
func (s *CatalogService) BooksBySeries(ctx context.Context, access accessutil.Access, series, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Series: series,
		Sort:   books.SortSeries,
		Cursor: cursor,
	})
}

// BooksByFormat returns books matching format, sorted by title.
func (s *CatalogService) BooksByFormat(ctx context.Context, access accessutil.Access, format books.Format, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Format: format,
		Sort:   books.SortTitle,
		Cursor: cursor,
	})
}

// Search searches readable books by title, authors, or series metadata.
func (s *CatalogService) Search(ctx context.Context, access accessutil.Access, query, cursor string) (PageResult, error) {
	return s.listPage(ctx, access, books.ListLibraryParams{
		Query:  query,
		Sort:   books.SortTitle,
		Cursor: cursor,
	})
}

// Authors returns readable non-audiobook authors with counts and covers.
func (s *CatalogService) Authors(ctx context.Context, access accessutil.Access) ([]books.Group, bool, error) {
	built, err := s.BuiltSerials(ctx)
	if err != nil {
		return nil, false, err
	}
	if len(built) == 0 {
		return nil, true, nil
	}
	groups, err := books.ListAuthors(ctx, books.GroupsParams{
		DB:                s.database.Db,
		Access:            access,
		Serials:           built,
		ExcludeAudiobooks: true,
	})
	return groups, false, err
}

// AuthorsPage returns a bounded page of readable non-audiobook authors.
func (s *CatalogService) AuthorsPage(ctx context.Context, access accessutil.Access, cursor string) (GroupPageResult, error) {
	if _, err := decodeOffsetCursor(cursor); err != nil {
		return GroupPageResult{}, err
	}
	groups, indexing, err := s.Authors(ctx, access)
	if err != nil {
		return GroupPageResult{}, err
	}
	if indexing {
		return GroupPageResult{Indexing: true}, nil
	}
	page, next, err := paginateSlice(groups, cursor, defaultPageSize)
	if err != nil {
		return GroupPageResult{}, err
	}
	total := len(groups)
	return GroupPageResult{Groups: page, NextCursor: next, Total: &total}, nil
}

// Series returns readable non-audiobook series with counts and covers.
func (s *CatalogService) Series(ctx context.Context, access accessutil.Access) ([]books.Group, bool, error) {
	built, err := s.BuiltSerials(ctx)
	if err != nil {
		return nil, false, err
	}
	if len(built) == 0 {
		return nil, true, nil
	}
	groups, err := books.ListSeries(ctx, books.GroupsParams{
		DB:                s.database.Db,
		Access:            access,
		Serials:           built,
		ExcludeAudiobooks: true,
	})
	return groups, false, err
}

// SeriesPage returns a bounded page of readable non-audiobook series.
func (s *CatalogService) SeriesPage(ctx context.Context, access accessutil.Access, cursor string) (GroupPageResult, error) {
	if _, err := decodeOffsetCursor(cursor); err != nil {
		return GroupPageResult{}, err
	}
	groups, indexing, err := s.Series(ctx, access)
	if err != nil {
		return GroupPageResult{}, err
	}
	if indexing {
		return GroupPageResult{Indexing: true}, nil
	}
	page, next, err := paginateSlice(groups, cursor, defaultPageSize)
	if err != nil {
		return GroupPageResult{}, err
	}
	total := len(groups)
	return GroupPageResult{Groups: page, NextCursor: next, Total: &total}, nil
}

// Collections returns the caller's own private collections (audiobooks omitted).
func (s *CatalogService) Collections(ctx context.Context, access accessutil.Access) ([]books.Collection, error) {
	res, err := books.ListCollections(ctx, books.ListCollectionsParams{
		Queries:           s.database.Queries,
		Access:            access,
		ExcludeAudiobooks: true,
	})
	return res.Collections, err
}

// CollectionsPage returns a bounded page of the caller's own private
// collections.
func (s *CatalogService) CollectionsPage(ctx context.Context, access accessutil.Access, cursor string) (CollectionPageResult, error) {
	if _, err := decodeOffsetCursor(cursor); err != nil {
		return CollectionPageResult{}, err
	}
	cols, err := s.Collections(ctx, access)
	if err != nil {
		return CollectionPageResult{}, err
	}
	page, next, err := paginateSlice(cols, cursor, defaultPageSize)
	if err != nil {
		return CollectionPageResult{}, err
	}
	total := len(cols)
	return CollectionPageResult{Collections: page, NextCursor: next, Total: &total}, nil
}

// CollectionBooks returns the name and readable non-audiobook books of one of
// the caller's collections. Another account's collection returns
// books.ErrCollectionNotFound.
func (s *CatalogService) CollectionBooks(ctx context.Context, access accessutil.Access, collectionID int64) (string, []books.LibraryBook, error) {
	cols, err := s.Collections(ctx, access)
	if err != nil {
		return "", nil, err
	}
	var name string
	found := false
	for _, col := range cols {
		if col.ID == collectionID {
			name = col.Name
			found = true
			break
		}
	}
	if !found {
		return "", nil, books.ErrCollectionNotFound
	}
	res, err := books.ListCollectionBooks(ctx, books.ListCollectionBooksParams{
		Queries:           s.database.Queries,
		Access:            access,
		ID:                collectionID,
		ExcludeAudiobooks: true,
	})
	if err != nil {
		return "", nil, err
	}
	return name, res.Books, nil
}

// CollectionBooksPage returns the collection's name and a bounded page of its
// readable non-audiobook books.
func (s *CatalogService) CollectionBooksPage(ctx context.Context, access accessutil.Access, collectionID int64, cursor string) (string, PageResult, error) {
	if _, err := decodeOffsetCursor(cursor); err != nil {
		return "", PageResult{}, err
	}
	name, list, err := s.CollectionBooks(ctx, access, collectionID)
	if err != nil {
		return "", PageResult{}, err
	}
	page, next, err := paginateSlice(list, cursor, defaultPageSize)
	if err != nil {
		return "", PageResult{}, err
	}
	total := len(list)
	return name, PageResult{Books: page, NextCursor: next, Total: &total}, nil
}

// AvailableFormats returns only the format buckets that have at least one
// readable book for access.
func (s *CatalogService) AvailableFormats(ctx context.Context, access accessutil.Access) ([]FormatBucket, bool, error) {
	built, err := s.BuiltSerials(ctx)
	if err != nil {
		return nil, false, err
	}
	if len(built) == 0 {
		return nil, true, nil
	}
	var out []FormatBucket
	for _, bucket := range formatBuckets {
		res, err := books.ListLibrary(ctx, books.ListLibraryParams{
			DB:                s.database.Db,
			Access:            access,
			Serials:           built,
			Format:            bucket.Format,
			ExcludeAudiobooks: true,
			Limit:             1,
		})
		if err != nil {
			return nil, false, err
		}
		if len(res.Books) > 0 {
			out = append(out, bucket)
		}
	}
	return out, false, nil
}

// ResolveBook looks up book_library.id and verifies that it is a non-audiobook
// on a currently mounted drive that access may read. Unknown, unmounted,
// audiobook, and unreadable IDs all return books.ErrNoBook so IDs cannot be
// probed across accounts.
func (s *CatalogService) ResolveBook(ctx context.Context, access accessutil.Access, id int64) (books.Book, vfs.VFS, error) {
	if id <= 0 {
		return books.Book{}, nil, books.ErrNoBook
	}
	book, err := books.GetBookByID(ctx, s.database.Queries, id)
	if err != nil {
		return books.Book{}, nil, err
	}
	if book.Format == books.FormatAudiobook {
		return books.Book{}, nil, books.ErrNoBook
	}
	if !access.Check(book.DeviceSerial, book.RelPath, accessutil.Read).Readable {
		return books.Book{}, nil, books.ErrNoBook
	}
	fsys, err := vfs.FilesFS(s.registry, book.DeviceSerial)
	if errors.Is(err, vfs.ErrNotFound) {
		return books.Book{}, nil, books.ErrNoBook
	}
	if err != nil {
		return books.Book{}, nil, err
	}
	return book, fsys, nil
}

// downloadFilename returns a safe filename segment for acquisition links and
// Content-Disposition headers.
func downloadFilename(relPath string) string {
	name := path.Base(relPath)
	name = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f || r == '/' || r == '\\' {
			return '_'
		}
		return r
	}, name)
	if name == "" || name == "." || name == ".." {
		return "book"
	}
	return name
}

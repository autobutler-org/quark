package books

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/sqlutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Bounds on one account's collections (#4894).
const (
	// MaxCollections is how many collections one account keeps.
	MaxCollections = 200
	// MaxCollectionNameChars bounds a collection's name, in characters.
	MaxCollectionNameChars = 100
	// MaxCollectionBooks is how many books one collection holds, counting
	// the ones its owner can no longer read.
	MaxCollectionBooks = 1_000
	// MaxCollectionBooksPerRequest is how many books one add or remove names.
	MaxCollectionBooksPerRequest = 500
)

// The errors of the collection functions.
var (
	// ErrCollectionNotFound is an id the account holds no collection under,
	// another account's included.
	ErrCollectionNotFound = errors.New("collection not found")
	// ErrInvalidCollection is a malformed name or list of books.
	ErrInvalidCollection = errors.New("invalid collection request")
	// ErrCollectionNameTaken is a name another of the account's collections
	// has, without case.
	ErrCollectionNameTaken = errors.New("a collection with that name already exists")
	// ErrTooManyCollections is a new collection past MaxCollections.
	ErrTooManyCollections = fmt.Errorf("a person keeps at most %d collections", MaxCollections)
	// ErrTooManyCollectionBooks is an add that would take a collection past
	// MaxCollectionBooks.
	ErrTooManyCollectionBooks = fmt.Errorf("a collection holds at most %d books", MaxCollectionBooks)
	// ErrBookNotFound is a book that is not a book file, is absent, is on a
	// drive that is not attached, or that the caller may not read.
	ErrBookNotFound = errors.New("book not found")
)

// Collection is one of an account's collections, counted over the books its
// owner can read.
type Collection struct {
	ID        int64
	Name      string
	CreatedAt time.Time
	// BookCount is the books in it the owner can read.
	BookCount int
	// Cover is the first book added, of those the owner can read, that has a
	// cover; nil when none has.
	Cover *CoverRef
}

// ListCollectionsParams names the account whose collections to list.
type ListCollectionsParams struct {
	Queries db.Querier
	Access  accessutil.Access
	// ExcludeAudiobooks omits audiobooks from collection counts and covers.
	ExcludeAudiobooks bool
}

// ListCollectionsResult is the account's collections by name, without case.
type ListCollectionsResult struct {
	Collections []Collection
}

// ListCollections returns the caller's own collections, each with its count
// and cover. Books the caller cannot read are left out of both.
func ListCollections(ctx context.Context, params ListCollectionsParams) (ListCollectionsResult, error) {
	rows, err := params.Queries.ListBookCollections(ctx, params.Access.Principal().UserID)
	if err != nil {
		return ListCollectionsResult{}, err
	}
	collections, err := summarize(ctx, params.Queries, params.Access, rows, params.ExcludeAudiobooks)
	return ListCollectionsResult{Collections: collections}, err
}

// CreateCollectionParams is a new collection for an account.
type CreateCollectionParams struct {
	Queries db.Querier
	UserID  int64
	Name    string
}

// CreateCollectionResult is the collection as stored, with no books.
type CreateCollectionResult struct {
	Collection Collection
}

// CreateCollection stores an empty collection. A malformed name is
// ErrInvalidCollection, one already used is ErrCollectionNameTaken, and a
// collection past MaxCollections is ErrTooManyCollections.
func CreateCollection(ctx context.Context, params CreateCollectionParams) (CreateCollectionResult, error) {
	name, err := collectionName(params.Name)
	if err != nil {
		return CreateCollectionResult{}, err
	}
	count, err := params.Queries.CountBookCollections(ctx, params.UserID)
	if err != nil {
		return CreateCollectionResult{}, err
	}
	if count >= MaxCollections {
		return CreateCollectionResult{}, ErrTooManyCollections
	}
	row, err := params.Queries.CreateBookCollection(ctx, db.CreateBookCollectionParams{UserID: params.UserID, Name: name})
	if sqlutil.IsUniqueConstraintErr(err) {
		return CreateCollectionResult{}, ErrCollectionNameTaken
	}
	if err != nil {
		return CreateCollectionResult{}, err
	}
	return CreateCollectionResult{Collection: Collection{ID: row.ID, Name: row.Name, CreatedAt: row.CreatedAt.UTC()}}, nil
}

// RenameCollectionParams names one of an account's collections and its new
// name.
type RenameCollectionParams struct {
	Queries db.Querier
	Access  accessutil.Access
	ID      int64
	Name    string
}

// RenameCollectionResult is the renamed collection with its count and cover.
type RenameCollectionResult struct {
	Collection Collection
}

// RenameCollection renames one of the caller's collections. Errors as
// CreateCollection, and ErrCollectionNotFound.
func RenameCollection(ctx context.Context, params RenameCollectionParams) (RenameCollectionResult, error) {
	name, err := collectionName(params.Name)
	if err != nil {
		return RenameCollectionResult{}, err
	}
	row, err := params.Queries.RenameBookCollection(ctx, db.RenameBookCollectionParams{
		ID: params.ID, UserID: params.Access.Principal().UserID, Name: name,
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return RenameCollectionResult{}, ErrCollectionNotFound
	case sqlutil.IsUniqueConstraintErr(err):
		return RenameCollectionResult{}, ErrCollectionNameTaken
	case err != nil:
		return RenameCollectionResult{}, err
	}
	collection, err := summarizeOne(ctx, params.Queries, params.Access, row)
	return RenameCollectionResult{Collection: collection}, err
}

// DeleteCollection drops one of an account's collections; the books stay
// where they are. ErrCollectionNotFound for an id the account does not hold.
func DeleteCollection(ctx context.Context, queries db.Querier, userID, id int64) error {
	deleted, err := queries.DeleteBookCollection(ctx, db.DeleteBookCollectionParams{ID: id, UserID: userID})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return ErrCollectionNotFound
	}
	return nil
}

// AddCollectionBooksParams names books to put in one of the caller's
// collections.
type AddCollectionBooksParams struct {
	DB     *sql.DB
	Access accessutil.Access
	// Registry finds each book's drive, to check the file is there.
	Registry vfs.Registry
	ID       int64
	Books    []BookRef
}

// AddCollectionBooksResult is the collection after the add.
type AddCollectionBooksResult struct {
	Collection Collection
	// Added is how many of the books were not in it already.
	Added int
}

// AddCollectionBooks puts books in one of the caller's collections; a book
// already in it keeps its place. Every book must be a book file the caller
// can read, or nothing is added and the answer is ErrBookNotFound. An add
// that would take the collection past MaxCollectionBooks adds nothing and is
// ErrTooManyCollectionBooks.
func AddCollectionBooks(ctx context.Context, params AddCollectionBooksParams) (AddCollectionBooksResult, error) {
	refs, err := bookRefs(params.Books)
	if err != nil {
		return AddCollectionBooksResult{}, err
	}
	queries := db.NewQueries(params.DB)
	row, err := ownCollection(ctx, queries, params.Access.Principal().UserID, params.ID)
	if err != nil {
		return AddCollectionBooksResult{}, err
	}
	for _, ref := range refs {
		ok, err := readableBook(ctx, params.Access, params.Registry, ref)
		if err != nil {
			return AddCollectionBooksResult{}, err
		}
		if !ok {
			return AddCollectionBooksResult{}, fmt.Errorf("%w: %s", ErrBookNotFound, ref.RelPath)
		}
	}
	var added int64
	err = db.InTx(ctx, params.DB, func(q db.Querier) error {
		for _, ref := range refs {
			n, err := q.AddBookCollectionItem(ctx, db.AddBookCollectionItemParams{
				CollectionID: row.ID, DeviceSerial: ref.DeviceSerial, RelPath: ref.RelPath,
			})
			if err != nil {
				return err
			}
			added += n
		}
		count, err := q.CountBookCollectionItems(ctx, row.ID)
		if err != nil {
			return err
		}
		if count > MaxCollectionBooks {
			return ErrTooManyCollectionBooks
		}
		return nil
	})
	if err != nil {
		return AddCollectionBooksResult{}, err
	}
	collection, err := summarizeOne(ctx, queries, params.Access, row)
	return AddCollectionBooksResult{Collection: collection, Added: int(added)}, err
}

// RemoveCollectionBooksParams names books to take out of one of the caller's
// collections.
type RemoveCollectionBooksParams struct {
	Queries db.Querier
	Access  accessutil.Access
	ID      int64
	Books   []BookRef
}

// RemoveCollectionBooksResult is the collection after the removal.
type RemoveCollectionBooksResult struct {
	Collection Collection
	// Removed is how many of the books were in it.
	Removed int
}

// RemoveCollectionBooks takes books out of one of the caller's collections,
// never touching the files. A book not in it is skipped.
func RemoveCollectionBooks(ctx context.Context, params RemoveCollectionBooksParams) (RemoveCollectionBooksResult, error) {
	refs, err := bookRefs(params.Books)
	if err != nil {
		return RemoveCollectionBooksResult{}, err
	}
	row, err := ownCollection(ctx, params.Queries, params.Access.Principal().UserID, params.ID)
	if err != nil {
		return RemoveCollectionBooksResult{}, err
	}
	var removed int64
	for _, ref := range refs {
		n, err := params.Queries.RemoveBookCollectionItem(ctx, db.RemoveBookCollectionItemParams{
			CollectionID: row.ID, DeviceSerial: ref.DeviceSerial, RelPath: ref.RelPath,
		})
		if err != nil {
			return RemoveCollectionBooksResult{}, err
		}
		removed += n
	}
	collection, err := summarizeOne(ctx, params.Queries, params.Access, row)
	return RemoveCollectionBooksResult{Collection: collection, Removed: int(removed)}, err
}

// ListCollectionBooksParams names one of the caller's collections.
type ListCollectionBooksParams struct {
	Queries db.Querier
	Access  accessutil.Access
	ID      int64
	// ExcludeAudiobooks omits audiobooks from the returned books.
	ExcludeAudiobooks bool
}

// ListCollectionBooksResult is the collection's books, oldest added first.
type ListCollectionBooksResult struct {
	Books []LibraryBook
}

// ListCollectionBooks returns the books in one of the caller's collections
// that the caller can read and the library has indexed, each with the
// caller's reading state.
func ListCollectionBooks(ctx context.Context, params ListCollectionBooksParams) (ListCollectionBooksResult, error) {
	userID := params.Access.Principal().UserID
	if _, err := ownCollection(ctx, params.Queries, userID, params.ID); err != nil {
		return ListCollectionBooksResult{}, err
	}
	rows, err := params.Queries.ListBookCollectionBooks(ctx, db.ListBookCollectionBooksParams{CollectionID: params.ID, UserID: userID})
	if err != nil {
		return ListCollectionBooksResult{}, err
	}
	out := ListCollectionBooksResult{Books: make([]LibraryBook, 0, len(rows))}
	for _, row := range rows {
		if params.ExcludeAudiobooks && Format(row.BookLibrary.Format) == FormatAudiobook {
			continue
		}
		if !readable(params.Access, row.BookLibrary.DeviceSerial, row.BookLibrary.RelPath) {
			continue
		}
		b := LibraryBook{Book: bookFromRow(row.BookLibrary), Progress: row.Progress, Finished: row.Finished}
		if row.LastRead.Valid {
			b.LastRead = row.LastRead.Time.UTC()
		} else if row.PlaybackLastRead.Valid {
			b.LastRead = row.PlaybackLastRead.Time.UTC()
		}
		out.Books = append(out.Books, b)
	}
	return out, nil
}

// ownCollection is the caller's collection under id, or ErrCollectionNotFound.
func ownCollection(ctx context.Context, queries db.Querier, userID, id int64) (db.BookCollection, error) {
	row, err := queries.GetBookCollection(ctx, db.GetBookCollectionParams{ID: id, UserID: userID})
	if errors.Is(err, sql.ErrNoRows) {
		return db.BookCollection{}, ErrCollectionNotFound
	}
	return row, err
}

// collectionName trims a name and checks it: not empty, no control
// characters, at most MaxCollectionNameChars.
func collectionName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	switch {
	case name == "":
		return "", fmt.Errorf("%w: name is required", ErrInvalidCollection)
	case !utf8.ValidString(name) || strings.ContainsFunc(name, unicode.IsControl):
		return "", fmt.Errorf("%w: name has characters a name cannot hold", ErrInvalidCollection)
	case utf8.RuneCountInString(name) > MaxCollectionNameChars:
		return "", fmt.Errorf("%w: name is over %d characters", ErrInvalidCollection, MaxCollectionNameChars)
	}
	return name, nil
}

// bookRefs canonicalizes and de-duplicates the books a request names, at
// least one and at most MaxCollectionBooksPerRequest.
func bookRefs(books []BookRef) ([]BookRef, error) {
	if len(books) == 0 || len(books) > MaxCollectionBooksPerRequest {
		return nil, fmt.Errorf("%w: name 1 to %d books", ErrInvalidCollection, MaxCollectionBooksPerRequest)
	}
	seen := make(map[BookRef]bool, len(books))
	out := make([]BookRef, 0, len(books))
	for _, b := range books {
		ref := BookRef{DeviceSerial: b.DeviceSerial, RelPath: accessutil.Canonical(b.RelPath)}
		if ref.RelPath == "" {
			return nil, fmt.Errorf("%w: every book needs a relPath", ErrInvalidCollection)
		}
		if !seen[ref] {
			seen[ref] = true
			out = append(out, ref)
		}
	}
	return out, nil
}

// readable reports whether the caller may read the book at a path.
func readable(access accessutil.Access, serial, relPath string) bool {
	return access.Principal().IsAdmin || access.Check(serial, relPath, accessutil.Read).Readable
}

// readableBook reports whether a book file or folder audiobook the caller can
// read is at ref.
func readableBook(ctx context.Context, access accessutil.Access, registry vfs.Registry, ref BookRef) (bool, error) {
	if outsideLibrary(ref.RelPath) || !readable(access, ref.DeviceSerial, ref.RelPath) {
		return false, nil
	}
	fsys, err := vfs.FilesFS(registry, ref.DeviceSerial)
	if errors.Is(err, vfs.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	info, err := fsys.Stat(ctx, ref.RelPath)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrPermissionDenied) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if info.IsDir {
		folder, err := audiobookutil.ClassifyFolder(ctx, fsys, ref.RelPath, func(c context.Context, fi vfs.FileInfo) string {
			return music.ReadGenre(c, fsys, fi)
		})
		return folder.IsAudiobook, err
	}
	return IsBookPath(ref.RelPath), nil
}

// summarize counts each collection's readable, indexed books and picks its
// cover, the first added of them with one.
func summarize(ctx context.Context, queries db.Querier, access accessutil.Access, rows []db.BookCollection, excludeAudiobooks bool) ([]Collection, error) {
	entries, err := queries.ListBookCollectionEntries(ctx, access.Principal().UserID)
	if err != nil {
		return nil, err
	}
	byID := make(map[int64]*Collection, len(rows))
	out := make([]Collection, len(rows))
	for i, row := range rows {
		out[i] = Collection{ID: row.ID, Name: row.Name, CreatedAt: row.CreatedAt.UTC()}
		byID[row.ID] = &out[i]
	}
	for _, e := range entries {
		c := byID[e.CollectionID]
		if c == nil || (excludeAudiobooks && Format(e.Format) == FormatAudiobook) || !readable(access, e.DeviceSerial, e.RelPath) {
			continue
		}
		c.BookCount++
		if cover := (Cover{Kind: CoverKind(e.CoverKind), Path: e.CoverPath}); c.Cover == nil && cover.Kind != CoverNone {
			c.Cover = &CoverRef{BookRef: BookRef{DeviceSerial: e.DeviceSerial, RelPath: e.RelPath}, BookID: e.BookID, Version: cover.Version()}
		}
	}
	return out, nil
}

func summarizeOne(ctx context.Context, queries db.Querier, access accessutil.Access, row db.BookCollection) (Collection, error) {
	out, err := summarize(ctx, queries, access, []db.BookCollection{row}, false)
	if err != nil {
		return Collection{}, err
	}
	return out[0], nil
}

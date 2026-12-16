package books

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// ScannerVersion is stored on every row. Raise it when [ReadMetadata]
	// improves: a backfill re-reads every row stored under an older version.
	ScannerVersion = 1
	// FileTimeout bounds reading one book's metadata.
	FileTimeout = 10 * time.Second
	// DefaultLimit is the page [ListLibrary] returns when the caller names
	// none.
	DefaultLimit = 100
	// MaxLimit is the largest page [ListLibrary] returns.
	MaxLimit = 500

	// backfillWorkers is how many books a backfill reads at once. The walk
	// waits when they are all busy, so a pass holds at most this many books
	// open and queues nothing.
	backfillWorkers = 2
	// streamBatch is how many rows a non-admin's listing reads at a time.
	streamBatch = 500
)

// ErrInvalidSort is a [Sort] that is not one of the named ones.
var ErrInvalidSort = errors.New("books: invalid sort")

// IsBookPath reports whether the library indexes the file at p: a PDF or an
// EPUB outside the trash and the backup folders.
func IsBookPath(p string) bool {
	p = accessutil.Canonical(p)
	return p != "" && isBook(path.Base(p)) && !storageutil.IsTrashPath(p) && !storageutil.IsBackupPath(p)
}

// IndexBook reads the book at relPath and stores its row. A file whose size,
// modified time and [ScannerVersion] match its row is not opened. Indexed
// reports whether a row was written. A path that is not a book, or names a
// folder, does nothing.
func IndexBook(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, relPath string) (indexed bool, err error) {
	relPath = accessutil.Canonical(relPath)
	if !IsBookPath(relPath) {
		return false, nil
	}
	fi, err := fsys.Stat(ctx, relPath)
	if err != nil {
		return false, err
	}
	if fi.IsDir {
		return false, nil
	}
	stored, err := db.NewQueries(sqlDB).GetBookScanState(ctx, db.GetBookScanStateParams{DeviceSerial: serial, RelPath: relPath})
	switch {
	case err == nil && unchanged(scanState(stored), fi):
		return false, nil
	case err != nil && !errors.Is(err, sql.ErrNoRows):
		return false, err
	}
	if err := indexFile(ctx, sqlDB, fsys, serial, relPath, fi); err != nil {
		return false, err
	}
	return true, nil
}

// scanState is what the unchanged-file check compares.
type scanState struct {
	Size, Mtime, ScannerVersion int64
}

func unchanged(s scanState, fi vfs.FileInfo) bool {
	return s == scanState{Size: fi.Size, Mtime: fi.ModTime.Unix(), ScannerVersion: ScannerVersion}
}

// indexFile reads one book's metadata and upserts its row. A book whose
// metadata cannot be read is still a row, titled from its file name; only a
// file that cannot be opened is an error.
func indexFile(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, relPath string, fi vfs.FileInfo) error {
	m, err := ReadMetadata(ctx, fsys, relPath)
	if err != nil {
		return err
	}
	names := make([]string, 0, len(m.Authors))
	authorSort := ""
	for i, a := range m.Authors {
		names = append(names, a.Name)
		if i == 0 {
			authorSort = a.SortName
		}
	}
	return db.NewQueries(sqlDB).UpsertBook(ctx, db.UpsertBookParams{
		DeviceSerial:   serial,
		RelPath:        relPath,
		Format:         string(m.Format),
		Title:          m.Title,
		SortTitle:      m.SortTitle,
		Authors:        jsonList(names),
		AuthorSort:     authorSort,
		Series:         m.Series,
		SeriesIndex:    m.SeriesIndex,
		Language:       m.Language,
		Publisher:      m.Publisher,
		Published:      m.Published,
		Description:    m.Description,
		Identifiers:    jsonList(m.Identifiers),
		PageCount:      int64(m.PageCount),
		CoverKind:      string(m.Cover.Kind),
		CoverPath:      m.Cover.Path,
		Size:           fi.Size,
		Mtime:          fi.ModTime.Unix(),
		ScannerVersion: ScannerVersion,
	})
}

// jsonList encodes a list of strings as a JSON array, leaving '&', '<' and
// '>' as they are so a LIKE on the column finds them.
func jsonList(list []string) string {
	if list == nil {
		list = []string{}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(list) // a []string always encodes
	return strings.TrimSpace(buf.String())
}

// BackfillResult counts what a backfill pass did.
type BackfillResult struct {
	// Scanned is the books the walk reached.
	Scanned int
	// Indexed is the books read and stored.
	Indexed int
	// Unchanged is the books skipped because their row was current.
	Unchanged int
	// Failed is the books that could not be read.
	Failed int
	// Deleted is the rows dropped because their file is gone.
	Deleted int
}

// Changed reports whether the pass wrote or dropped a row.
func (r BackfillResult) Changed() bool { return r.Indexed > 0 || r.Deleted > 0 }

// DeviceScan is one device's backfill, fed by a walk the caller drives: the
// ingestion pipeline's single walk, or [BackfillDevice]'s own. [DeviceScan.Visit]
// skips an unchanged book and hands a changed one to a small pool of readers;
// [DeviceScan.Finish] waits for them and, after a walk that finished, drops
// the rows the walk did not reach.
type DeviceScan struct {
	db     *sql.DB
	fsys   vfs.VFS
	serial string
	// unseen starts as every stored row and loses each one the walk
	// reaches.
	unseen map[string]scanState
	work   chan vfs.FileInfo
	done   chan struct{}
	wg     sync.WaitGroup

	mu     sync.Mutex
	result BackfillResult
}

// NewDeviceScan loads the device's stored scan states and starts the
// readers, which stop when ctx ends or [DeviceScan.Finish] runs.
func NewDeviceScan(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial string) (*DeviceScan, error) {
	stored, err := db.NewQueries(sqlDB).ListBookScanStates(ctx, serial)
	if err != nil {
		return nil, err
	}
	s := &DeviceScan{
		db:     sqlDB,
		fsys:   fsys,
		serial: serial,
		unseen: make(map[string]scanState, len(stored)),
		work:   make(chan vfs.FileInfo),
		done:   make(chan struct{}),
	}
	for _, row := range stored {
		s.unseen[row.RelPath] = scanState{Size: row.Size, Mtime: row.Mtime, ScannerVersion: row.ScannerVersion}
	}
	for range backfillWorkers {
		s.wg.Add(1)
		go s.read(ctx)
	}
	return s, nil
}

func (s *DeviceScan) read(ctx context.Context) {
	defer s.wg.Done()
	for fi := range s.work {
		fileCtx, cancel := context.WithTimeout(ctx, FileTimeout)
		err := indexFile(fileCtx, s.db, s.fsys, s.serial, fi.Path, fi)
		cancel()
		s.mu.Lock()
		if err != nil {
			s.result.Failed++
		} else {
			s.result.Indexed++
		}
		s.mu.Unlock()
	}
}

// Visit takes one folder or file from the walk. A changed book waits for a
// free reader, so Visit blocks while every reader is busy.
func (s *DeviceScan) Visit(ctx context.Context, fi vfs.FileInfo) error {
	relPath := accessutil.Canonical(fi.Path)
	if fi.IsDir {
		// A row at a path that is now a folder is stale.
		if _, ok := s.unseen[relPath]; ok {
			delete(s.unseen, relPath)
			if err := s.deleteRow(ctx, relPath); err != nil {
				return err
			}
		}
		return nil
	}
	if !IsBookPath(relPath) {
		return nil
	}
	state, known := s.unseen[relPath]
	delete(s.unseen, relPath)
	s.mu.Lock()
	s.result.Scanned++
	skip := known && unchanged(state, fi)
	if skip {
		s.result.Unchanged++
	}
	s.mu.Unlock()
	if skip {
		return nil
	}
	fi.Path = relPath
	select {
	case s.work <- fi:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (s *DeviceScan) deleteRow(ctx context.Context, relPath string) error {
	if err := db.NewQueries(s.db).DeleteBook(ctx, db.DeleteBookParams{DeviceSerial: s.serial, RelPath: relPath}); err != nil {
		return err
	}
	s.mu.Lock()
	s.result.Deleted++
	s.mu.Unlock()
	return nil
}

// Finish waits for the readers and, when completed, drops every row the walk
// did not reach. A walk that did not finish deletes nothing.
func (s *DeviceScan) Finish(ctx context.Context, completed bool) (BackfillResult, error) {
	close(s.work)
	s.wg.Wait()
	if completed {
		for relPath := range s.unseen {
			if err := s.deleteRow(ctx, relPath); err != nil {
				return s.result, err
			}
		}
	}
	return s.result, nil
}

// BackfillDevice brings a device's rows in step with its files by walking it
// through a [DeviceScan]. A device that is not mounted keeps its rows;
// [DropDevice] is how a drive that went away loses them.
func BackfillDevice(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial string) (BackfillResult, error) {
	scan, err := NewDeviceScan(ctx, sqlDB, fsys, serial)
	if err != nil {
		return BackfillResult{}, err
	}
	walkErr := vfs.Walk(ctx, fsys, "", func(fi vfs.FileInfo) error {
		if fi.IsDir && storageutil.IsBackupPath(fi.Path) {
			return fs.SkipDir
		}
		return scan.Visit(ctx, fi)
	})
	res, err := scan.Finish(ctx, walkErr == nil)
	switch {
	case errors.Is(walkErr, vfs.ErrNotFound):
		return res, nil
	case walkErr != nil:
		return res, fmt.Errorf("book backfill of serial %q: %w", serial, walkErr)
	}
	return res, err
}

// DeletePath drops the book at relPath and every book under it, since a
// folder delete names only the folder. It returns the rows dropped.
func DeletePath(ctx context.Context, sqlDB *sql.DB, serial, relPath string) (int64, error) {
	relPath = accessutil.Canonical(relPath)
	if relPath == "" {
		return 0, nil
	}
	return db.NewQueries(sqlDB).DeleteBooksUnder(ctx, db.DeleteBooksUnderParams{DeviceSerial: serial, RelPath: relPath})
}

// MovePath rewrites the path of the book at oldPath and of every book under
// it, without reading a file. Rows already at the destination are replaced.
// A move into the trash or a backup folder, or a rename to a name that is no
// longer a book, drops the rows instead. It returns the rows moved; a caller
// that gets 0 for a book path reads it with [IndexBook].
func MovePath(ctx context.Context, sqlDB *sql.DB, serial, oldPath, newPath string) (int64, error) {
	oldPath, newPath = accessutil.Canonical(oldPath), accessutil.Canonical(newPath)
	if oldPath == "" || oldPath == newPath {
		return 0, nil
	}
	if newPath == "" || storageutil.IsTrashPath(newPath) || storageutil.IsBackupPath(newPath) ||
		(isBook(path.Base(oldPath)) && !isBook(path.Base(newPath))) {
		_, err := DeletePath(ctx, sqlDB, serial, oldPath)
		return 0, err
	}
	var moved int64
	err := db.InTx(ctx, sqlDB, func(q db.Querier) error {
		if _, err := q.DeleteBooksUnder(ctx, db.DeleteBooksUnderParams{DeviceSerial: serial, RelPath: newPath}); err != nil {
			return err
		}
		n, err := q.MoveBooks(ctx, db.MoveBooksParams{DeviceSerial: serial, OldRelPath: oldPath, NewRelPath: newPath})
		moved = n
		return err
	})
	return moved, err
}

// DropDevice deletes every row of a device. It returns the rows dropped.
func DropDevice(ctx context.Context, sqlDB *sql.DB, serial string) (int64, error) {
	return db.NewQueries(sqlDB).DeleteBooksBySerial(ctx, serial)
}

// Book is one book in the library.
type Book struct {
	ID           int64
	DeviceSerial string
	RelPath      string
	Format       Format
	Title        string
	SortTitle    string
	Authors      []string
	// AuthorSort is the first author's sort name.
	AuthorSort  string
	Series      string
	SeriesIndex float64
	Language    string
	Publisher   string
	Published   string
	Description string
	Identifiers []string
	PageCount   int
	Cover       Cover
	Size        int64
	ModTime     time.Time
	IndexedAt   time.Time
}

func bookFromRow(row db.BookLibrary) Book {
	b := Book{
		ID:           row.ID,
		DeviceSerial: row.DeviceSerial,
		RelPath:      row.RelPath,
		Format:       Format(row.Format),
		Title:        row.Title,
		SortTitle:    row.SortTitle,
		AuthorSort:   row.AuthorSort,
		Series:       row.Series,
		SeriesIndex:  row.SeriesIndex,
		Language:     row.Language,
		Publisher:    row.Publisher,
		Published:    row.Published,
		Description:  row.Description,
		PageCount:    int(row.PageCount),
		Cover:        Cover{Kind: CoverKind(row.CoverKind), Path: row.CoverPath},
		Size:         row.Size,
		ModTime:      time.Unix(row.Mtime, 0).UTC(),
		IndexedAt:    row.IndexedAt,
	}
	// The columns are written by jsonList; a row that does not parse lists
	// nothing rather than failing the page.
	_ = json.Unmarshal([]byte(row.Authors), &b.Authors)
	_ = json.Unmarshal([]byte(row.Identifiers), &b.Identifiers)
	return b
}

// Sort orders a library listing.
type Sort string

// The sorts. Every one falls back to the sort title.
const (
	SortTitle  Sort = "title"
	SortAuthor Sort = "author"
	// SortAdded is newest first.
	SortAdded Sort = "added"
)

// ListLibraryParams is a page of the library for one caller.
type ListLibraryParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	// Query keeps the books whose title, authors or series contain it,
	// without case. Empty keeps every book.
	Query string
	// Format keeps one format when set.
	Format Format
	// Sort is SortTitle when empty.
	Sort   Sort
	Offset int
	// Limit is DefaultLimit when zero or less and at most MaxLimit.
	Limit int
}

// ListLibraryResult is a page and how many books the caller can see.
type ListLibraryResult struct {
	Books []Book
	Total int
}

// ListLibrary returns a sorted page of the books the caller can read. A book
// on a path the caller's access does not reach is neither listed nor counted.
func ListLibrary(params ListLibraryParams) (ListLibraryResult, error) {
	sort := params.Sort
	switch sort {
	case "":
		sort = SortTitle
	case SortTitle, SortAuthor, SortAdded:
	default:
		return ListLibraryResult{}, ErrInvalidSort
	}
	limit := params.Limit
	if limit <= 0 {
		limit = DefaultLimit
	}
	limit, offset := min(limit, MaxLimit), max(params.Offset, 0)
	q := db.NewQueries(params.DB)
	list := db.ListBooksParams{Pattern: LikePattern(params.Query), Format: string(params.Format), Sort: string(sort)}

	if params.Access.Principal().IsAdmin {
		list.Limit, list.Offset = int64(limit), int64(offset)
		rows, err := q.ListBooks(params.Ctx, list)
		if err != nil {
			return ListLibraryResult{}, err
		}
		total, err := q.CountBooks(params.Ctx, db.CountBooksParams{Pattern: list.Pattern, Format: list.Format})
		if err != nil {
			return ListLibraryResult{}, err
		}
		result := ListLibraryResult{Books: make([]Book, 0, len(rows)), Total: int(total)}
		for _, row := range rows {
			result.Books = append(result.Books, bookFromRow(row))
		}
		return result, nil
	}

	// Walk the sorted matches in batches, counting every readable one and
	// keeping those that fall on the requested page.
	result := ListLibraryResult{Books: make([]Book, 0, MaxLimit)}
	list.Limit = streamBatch
	for list.Offset = 0; ; list.Offset += streamBatch {
		rows, err := q.ListBooks(params.Ctx, list)
		if err != nil {
			return ListLibraryResult{}, err
		}
		for _, row := range rows {
			if !params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
				continue
			}
			if result.Total >= offset && len(result.Books) < limit {
				result.Books = append(result.Books, bookFromRow(row))
			}
			result.Total++
		}
		if len(rows) < streamBatch {
			return result, nil
		}
	}
}

// likeEscaper escapes LIKE's wildcards and its escape character.
var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

// LikePattern is the lowercased LIKE pattern, with '\' escaping, that finds
// q anywhere in a column: what the books queries take as pattern.
func LikePattern(q string) string {
	return "%" + likeEscaper.Replace(strings.ToLower(q)) + "%"
}

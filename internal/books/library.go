package books

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"math"
	"path"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// ScannerVersion is stored on every row. Raise it when [ReadMetadata]
	// improves: a backfill re-reads every row stored under an older version.
	// 2 strips the markup from descriptions (#4896).
	// 3 indexes .m4b and one-book-per-folder audiobooks (#4932).
	// 4 indexes KOReader partial-MD5 and filename-MD5 hashes (#4922).
	ScannerVersion = 4
	// FileTimeout bounds reading one book's metadata.
	FileTimeout = 10 * time.Second
	// MaxLimit is the largest page [ListLibrary] returns.
	MaxLimit = 500

	// backfillWorkers is how many books a backfill reads at once. The walk
	// waits when they are all busy, so a pass holds at most this many books
	// open and queues nothing.
	backfillWorkers = 2
	// streamBatch is how many rows a non-admin's listing reads at a time.
	streamBatch = 500
)

// The errors of a listing a caller asked for badly.
var (
	// ErrInvalidSort is a [Sort] that is not one of the named ones.
	ErrInvalidSort = errors.New("books: invalid sort")
	// ErrInvalidStatus is a [Status] that is not one of the named ones.
	ErrInvalidStatus = errors.New("books: invalid status")
	// ErrInvalidCursor is a cursor this listing did not hand out, or one
	// handed out for another sort.
	ErrInvalidCursor = errors.New("books: invalid cursor")
)

// IsBookPath reports whether the library indexes the file at p: a PDF, an
// EPUB, or a single-file audiobook (.m4b or an audio file placed directly in
// an Audiobooks or Books root) outside the trash and backup folders, a
// computer's backup in someone's home included.
func IsBookPath(p string) bool {
	p = accessutil.Canonical(p)
	if p == "" || outsideLibrary(p) {
		return false
	}
	return isBook(path.Base(p)) || audiobookutil.IsSingleFileAudiobook(p)
}

// IsChapterPath reports whether the audio file at p could be a chapter of an
// audiobook the library lists as one folder.
func IsChapterPath(p string) bool {
	return audiobookutil.IsAudioFile(p) && audiobookutil.IsIndexablePath(p) && !outsideLibrary(p)
}

// IndexPath indexes a single book file or re-evaluates the parent folder when
// relPath is an audio file that may belong to a one-book-per-folder audiobook.
// Changed reports whether any book_library row was written or removed.
func IndexPath(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, relPath string) (changed bool, err error) {
	relPath = accessutil.Canonical(relPath)
	if IsBookPath(relPath) {
		return IndexBook(ctx, sqlDB, fsys, serial, relPath)
	}
	if !IsChapterPath(relPath) {
		return false, nil
	}
	folder := audiobookutil.FolderOf(relPath)
	if folder == "" {
		return false, nil
	}
	return IndexAudiobookFolder(ctx, sqlDB, fsys, serial, folder)
}

// IndexAudiobookFolder classifies dir as an audiobook folder and upserts or
// removes its single book_library row accordingly. Unchanged folders (same
// total size, newest mtime, and ScannerVersion) are not re-read.
func IndexAudiobookFolder(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, dir string) (changed bool, err error) {
	dir = accessutil.Canonical(dir)
	if dir == "" || outsideLibrary(dir) {
		return false, nil
	}
	folder, err := audiobookutil.ClassifyFolder(ctx, fsys, dir, func(c context.Context, fi vfs.FileInfo) string {
		return music.ReadGenre(c, fsys, fi)
	})
	if err != nil {
		return false, err
	}
	if !folder.IsAudiobook {
		// Drop any stale folder-audiobook row if the folder no longer qualifies.
		if _, err := db.NewQueries(sqlDB).GetBookScanState(ctx, db.GetBookScanStateParams{DeviceSerial: serial, RelPath: dir}); err == nil {
			if err := db.NewQueries(sqlDB).DeleteBook(ctx, db.DeleteBookParams{DeviceSerial: serial, RelPath: dir}); err != nil {
				return false, err
			}
			return true, nil
		}
		return false, nil
	}
	fi := vfs.FileInfo{
		Name:    path.Base(dir),
		Path:    dir,
		Size:    folder.TotalSize,
		ModTime: folder.LatestModTime,
		IsDir:   true,
	}
	stored, err := db.NewQueries(sqlDB).GetBookScanState(ctx, db.GetBookScanStateParams{DeviceSerial: serial, RelPath: dir})
	switch {
	case err == nil && unchanged(scanState(stored), fi):
		return false, nil
	case err != nil && !errors.Is(err, sql.ErrNoRows):
		return false, err
	}
	if err := indexFile(ctx, sqlDB, fsys, serial, dir, fi); err != nil {
		return false, err
	}
	return true, nil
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

// indexFile reads one book's metadata and upserts its row, any correction laid
// over it. A book whose
// metadata cannot be read is still a row, titled from its file name; only a
// file that cannot be opened is an error.
func indexFile(ctx context.Context, sqlDB *sql.DB, fsys vfs.VFS, serial, relPath string, fi vfs.FileInfo) error {
	m, err := ReadMetadata(ctx, fsys, relPath)
	if err != nil {
		return err
	}
	return db.InTx(ctx, sqlDB, func(q db.Querier) error {
		return writeRow(ctx, q, serial, relPath, fi, m, func() (Correction, error) {
			return GetCorrection(ctx, q, serial, relPath)
		})
	})
}

// writeRow upserts a book's row with its correction laid over what the book
// says (#5228). The first upsert locks the row, so a scan and a save of the
// same book take turns: correction runs under that lock, and whichever goes
// second sees what the first committed.
func writeRow(ctx context.Context, q db.Querier, serial, relPath string, fi vfs.FileInfo, m Metadata, correction func() (Correction, error)) error {
	if err := q.UpsertBook(ctx, bookRow(serial, relPath, fi, m)); err != nil {
		return err
	}
	c, err := correction()
	if err != nil || c.IsEmpty() {
		return err
	}
	return q.UpsertBook(ctx, bookRow(serial, relPath, fi, m.corrected(c)))
}

func bookRow(serial, relPath string, fi vfs.FileInfo, m Metadata) db.UpsertBookParams {
	authorSort := ""
	if len(m.Authors) > 0 {
		authorSort = m.Authors[0].SortName
	}
	var koreaderHash, filenameMD5 string
	if m.Format != FormatAudiobook {
		koreaderHash = m.KOReaderHash
		filenameMD5 = FilenameMD5(relPath)
	}
	return db.UpsertBookParams{
		DeviceSerial:   serial,
		RelPath:        relPath,
		Format:         string(m.Format),
		Title:          m.Title,
		SortTitle:      m.SortTitle,
		Authors:        jsonList(m.details().Authors),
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
		KoreaderHash:   koreaderHash,
		FilenameMd5:    filenameMD5,
		Size:           fi.Size,
		Mtime:          fi.ModTime.Unix(),
		ScannerVersion: ScannerVersion,
	}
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
	// audioDirs records every folder holding non-.m4b audio files visited by
	// the walk so Finish can classify audiobook folders once per directory.
	audioDirs map[string]struct{}
	work      chan vfs.FileInfo
	done      chan struct{}
	wg        sync.WaitGroup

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
		db:        sqlDB,
		fsys:      fsys,
		serial:    serial,
		unseen:    make(map[string]scanState, len(stored)),
		audioDirs: map[string]struct{}{},
		work:      make(chan vfs.FileInfo),
		done:      make(chan struct{}),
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
		return nil
	}
	if IsBookPath(relPath) {
		return s.enqueue(ctx, relPath, fi)
	}
	if IsChapterPath(relPath) {
		if folder := audiobookutil.FolderOf(relPath); folder != "" {
			s.audioDirs[folder] = struct{}{}
		}
	}
	return nil
}

func (s *DeviceScan) enqueue(ctx context.Context, relPath string, fi vfs.FileInfo) error {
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

// Finish classifies visited audio folders, waits for the readers, and when
// completed drops every row the walk did not reach and records the device as
// [Backfilled]. A walk that did not finish deletes nothing.
func (s *DeviceScan) Finish(ctx context.Context, completed bool) (BackfillResult, error) {
	if completed {
		for _, dir := range slices.Sorted(maps.Keys(s.audioDirs)) {
			if ctx.Err() != nil {
				completed = false
				break
			}
			folder, err := audiobookutil.ClassifyFolder(ctx, s.fsys, dir, func(c context.Context, fi vfs.FileInfo) string {
				return music.ReadGenre(c, s.fsys, fi)
			})
			if err != nil || !folder.IsAudiobook {
				continue
			}
			fi := vfs.FileInfo{
				Name:    path.Base(dir),
				Path:    dir,
				Size:    folder.TotalSize,
				ModTime: folder.LatestModTime,
				IsDir:   true,
			}
			if err := s.enqueue(ctx, dir, fi); err != nil {
				completed = false
				break
			}
		}
	}
	close(s.work)
	s.wg.Wait()
	if !completed {
		return s.result, nil
	}
	for relPath := range s.unseen {
		if err := s.deleteRow(ctx, relPath); err != nil {
			return s.result, err
		}
	}
	return s.result, setBackfilled(ctx, s.db, s.serial, true)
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
	if newPath == "" || outsideLibrary(newPath) ||
		(IsBookPath(oldPath) && !IsBookPath(newPath)) {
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

// DropDevice deletes every row of a device and marks it not backfilled, so
// the drive's books are found by their files until its next backfill
// finishes. It returns the rows dropped.
func DropDevice(ctx context.Context, sqlDB *sql.DB, serial string) (int64, error) {
	n, err := db.NewQueries(sqlDB).DeleteBooksBySerial(ctx, serial)
	if err != nil {
		return n, err
	}
	return n, setBackfilled(ctx, sqlDB, serial, false)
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

// GetBookByID returns one indexed book by its stable book_library.id, or
// [ErrNoBook] when no row exists. The caller enforces accessutil.Access.
func GetBookByID(ctx context.Context, queries db.Querier, id int64) (Book, error) {
	row, err := queries.GetBookByID(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		return Book{}, ErrNoBook
	}
	if err != nil {
		return Book{}, err
	}
	return bookFromRow(row), nil
}

// Sort orders a library listing.
type Sort string

// The sorts. Every one falls back to the sort title.
const (
	SortTitle  Sort = "title"
	SortAuthor Sort = "author"
	// SortAdded is newest first.
	SortAdded Sort = "added"
	// SortRecent is the caller's most recently read first, then newest
	// added; unread books come after every book the caller has opened.
	SortRecent Sort = "recent"
	// SortSeries is series_index ascending (unnumbered books last), then sort
	// title.
	SortSeries Sort = "series"
)

// Status keeps the books in one of the caller's reading states.
type Status string

// The statuses. The empty Status keeps every book.
const (
	// StatusUnread is a book the caller has no reading state for.
	StatusUnread Status = "unread"
	// StatusReading is a book the caller has opened and not finished.
	StatusReading Status = "reading"
	// StatusFinished is a book the caller has finished.
	StatusFinished Status = "finished"
)

// LibraryBook is a book and the caller's own reading state for it (#4847).
type LibraryBook struct {
	Book
	// Progress is 0 to 1.
	Progress float64
	Finished bool
	// LastRead is when the caller last saved a place in the book; zero when
	// the book is unread.
	LastRead time.Time
}

// ListLibraryParams is a page of the library for one caller.
type ListLibraryParams struct {
	DB     *sql.DB
	Access accessutil.Access
	// Serials are the devices to list. A device left out is not listed.
	Serials []string
	// Query keeps the books whose title, authors or series contain it,
	// without case. Empty keeps every book.
	Query string
	// Author, when non-empty, keeps only books with an exact author name match
	// (case-insensitive).
	Author string
	// Series, when non-empty, keeps only books with an exact series name match
	// (case-insensitive).
	Series string
	// Format keeps one format when set.
	Format Format
	// ExcludeAudiobooks omits format = 'audiobook' rows when true.
	ExcludeAudiobooks bool
	// Status keeps one reading state when set.
	Status Status
	// Sort is SortTitle when empty.
	Sort Sort
	// Cursor is the NextCursor of the page before; empty for the first.
	Cursor string
	// Limit is the most books on the page, at most MaxLimit. Zero or less
	// lists every book on one page.
	Limit int
}

// ListLibraryResult is a page of the books the caller can read.
type ListLibraryResult struct {
	Books []LibraryBook
	// NextCursor names the next page; empty on the last one.
	NextCursor string
}

// libraryKey is a row's place in a sort: the key_ columns of ListBooks and
// the id. It is the cursor, with the sort it belongs to.
type libraryKey struct {
	Sort   Sort   `json:"s"`
	Author string `json:"a"`
	First  int64  `json:"f"`
	Second int64  `json:"n"`
	Title  string `json:"t"`
	ID     int64  `json:"i"`
}

// encode is the opaque cursor a client hands back.
func (k libraryKey) encode() string {
	data, _ := json.Marshal(k) // a struct of strings and integers always encodes
	return base64.RawURLEncoding.EncodeToString(data)
}

// decodeCursor reads a cursor for sort. The empty cursor is the first page:
// empty text and the lowest First sort before every row.
func decodeCursor(cursor string, sort Sort) (libraryKey, error) {
	if cursor == "" {
		return libraryKey{Sort: sort, First: math.MinInt64}, nil
	}
	var k libraryKey
	data, err := base64.RawURLEncoding.DecodeString(cursor)
	if err != nil || json.Unmarshal(data, &k) != nil || k.Sort != sort {
		return libraryKey{}, ErrInvalidCursor
	}
	return k, nil
}

// ListLibrary returns a sorted page of the books the caller can read, each
// with the caller's reading state. A book on a path the caller's access does
// not reach is not listed. The page is cut in SQL; a non-admin reads the
// sorted matches in batches and keeps the books it can read.
func ListLibrary(ctx context.Context, params ListLibraryParams) (ListLibraryResult, error) {
	sort := params.Sort
	switch sort {
	case "":
		sort = SortTitle
	case SortTitle, SortAuthor, SortAdded, SortRecent, SortSeries:
	default:
		return ListLibraryResult{}, ErrInvalidSort
	}
	switch params.Status {
	case "", StatusUnread, StatusReading, StatusFinished:
	default:
		return ListLibraryResult{}, ErrInvalidStatus
	}
	after, err := decodeCursor(params.Cursor, sort)
	if err != nil {
		return ListLibraryResult{}, err
	}
	limit := min(params.Limit, MaxLimit)
	admin := params.Access.Principal().IsAdmin
	list := db.ListBooksParams{
		UserID:            params.Access.Principal().UserID,
		Serials:           db.MarshalStringList(params.Serials),
		Pattern:           LikePattern(params.Query),
		Author:            params.Author,
		Series:            params.Series,
		Format:            string(params.Format),
		ExcludeAudiobooks: params.ExcludeAudiobooks,
		Status:            string(params.Status),
		Sort:              string(sort),
		Limit:             streamBatch,
	}
	if admin && limit > 0 {
		// Every row is readable: one more than the page says whether a
		// next page exists.
		list.Limit = int64(limit) + 1
	}

	result := ListLibraryResult{Books: []LibraryBook{}}
	var keys []libraryKey
	for {
		list.AfterAuthor, list.AfterFirst, list.AfterSecond, list.AfterTitle, list.AfterID =
			after.Author, after.First, after.Second, after.Title, after.ID
		rows, err := db.NewQueries(params.DB).ListBooks(ctx, list)
		if err != nil {
			return ListLibraryResult{}, err
		}
		for _, row := range rows {
			after = libraryKey{Sort: sort, Author: row.KeyAuthor, First: row.KeyFirst, Second: row.KeySecond, Title: row.KeyTitle, ID: row.ID}
			if !admin && !params.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
				continue
			}
			if limit > 0 && len(result.Books) == limit {
				// A readable book past the page: there is a next one.
				result.NextCursor = keys[limit-1].encode()
				return result, nil
			}
			result.Books = append(result.Books, libraryBookFromRow(row))
			keys = append(keys, after)
		}
		if int64(len(rows)) < list.Limit {
			return result, nil
		}
	}
}

func libraryBookFromRow(row db.ListBooksRow) LibraryBook {
	b := LibraryBook{
		Book: bookFromRow(db.BookLibrary{
			ID: row.ID, DeviceSerial: row.DeviceSerial, RelPath: row.RelPath, Format: row.Format,
			Title: row.Title, SortTitle: row.SortTitle, Authors: row.Authors, AuthorSort: row.AuthorSort,
			Series: row.Series, SeriesIndex: row.SeriesIndex, Language: row.Language, Publisher: row.Publisher,
			Published: row.Published, Description: row.Description, Identifiers: row.Identifiers,
			PageCount: row.PageCount, CoverKind: row.CoverKind, CoverPath: row.CoverPath, Size: row.Size,
			Mtime: row.Mtime, ScannerVersion: row.ScannerVersion, IndexedAt: row.IndexedAt,
		}),
		Progress: row.Progress,
		Finished: row.Finished,
	}
	if row.LastRead.Valid {
		b.LastRead = row.LastRead.Time.UTC()
	} else if row.PlaybackLastRead.Valid {
		b.LastRead = row.PlaybackLastRead.Time.UTC()
	}
	return b
}

// BookRef names one book file.
type BookRef struct {
	DeviceSerial string
	RelPath      string
}

// CoverRef names the book whose cover stands for a group or a collection.
type CoverRef struct {
	BookRef
	// BookID is the book's book_library.id when known.
	BookID int64
	// Version is the cover's [Cover.Version].
	Version string
}

// Group is an author or a series and the caller's books in it.
type Group struct {
	// Name is the spelling on the first book indexed.
	Name      string
	BookCount int
	// Cover is the first book indexed in the group that has a cover, nil
	// when none has.
	Cover *CoverRef
}

// GroupsParams names the caller and the devices whose books are grouped.
type GroupsParams struct {
	DB      *sql.DB
	Access  accessutil.Access
	Serials []string
	// ExcludeAudiobooks omits audiobook rows from group counts and covers.
	ExcludeAudiobooks bool
}

// ListAuthors returns every author with a book the caller can read, by name
// without case. Names that differ only in case are one author.
func ListAuthors(ctx context.Context, params GroupsParams) ([]Group, error) {
	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListBookAuthors(ctx, db.ListBookAuthorsParams{
			Serials:           db.MarshalStringList(params.Serials),
			ExcludeAudiobooks: params.ExcludeAudiobooks,
		})
		groups := make([]Group, 0, len(rows))
		for _, r := range rows {
			groups = append(groups, newGroup(r.Name, r.BookCount, r.CoverBookID, r.CoverDeviceSerial, r.CoverRelPath, r.CoverVersion))
		}
		return groups, err
	}
	return groupReadable(ctx, params, func(b Book) []string { return b.Authors })
}

// ListSeries returns every series with a book the caller can read, by name
// without case. Names that differ only in case are one series.
func ListSeries(ctx context.Context, params GroupsParams) ([]Group, error) {
	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListBookSeries(ctx, db.ListBookSeriesParams{
			Serials:           db.MarshalStringList(params.Serials),
			ExcludeAudiobooks: params.ExcludeAudiobooks,
		})
		groups := make([]Group, 0, len(rows))
		for _, r := range rows {
			groups = append(groups, newGroup(r.Name, r.BookCount, r.CoverBookID, r.CoverDeviceSerial, r.CoverRelPath, r.CoverVersion))
		}
		return groups, err
	}
	return groupReadable(ctx, params, func(b Book) []string {
		if b.Series == "" {
			return nil
		}
		return []string{b.Series}
	})
}

func newGroup(name string, count, coverBookID int64, coverSerial, coverPath, coverVersion string) Group {
	g := Group{Name: name, BookCount: int(count)}
	if coverPath != "" {
		g.Cover = &CoverRef{BookRef: BookRef{DeviceSerial: coverSerial, RelPath: coverPath}, BookID: coverBookID, Version: coverVersion}
	}
	return g
}

// groupReadable groups the books the caller can read by the names each one
// gives, in Go, as ListBookAuthors and ListBookSeries do for an admin.
func groupReadable(ctx context.Context, params GroupsParams, names func(Book) []string) ([]Group, error) {
	listed, err := ListLibrary(ctx, ListLibraryParams{
		DB:                params.DB,
		Access:            params.Access,
		Serials:           params.Serials,
		ExcludeAudiobooks: params.ExcludeAudiobooks,
	})
	if err != nil {
		return nil, err
	}
	type entry struct {
		group   Group
		firstID int64
		coverID int64
	}
	byKey := map[string]*entry{}
	for _, b := range listed.Books {
		for _, name := range names(b.Book) {
			key := strings.ToLower(name)
			e, ok := byKey[key]
			if !ok {
				e = &entry{group: Group{Name: name}, firstID: b.ID}
				byKey[key] = e
			}
			e.group.BookCount++
			if b.ID < e.firstID {
				e.group.Name, e.firstID = name, b.ID
			}
			if b.Cover.Kind != CoverNone && (e.group.Cover == nil || b.ID < e.coverID) {
				e.group.Cover = &CoverRef{
					BookRef: BookRef{DeviceSerial: b.DeviceSerial, RelPath: b.RelPath},
					BookID:  b.ID,
					Version: b.Cover.Version(),
				}
				e.coverID = b.ID
			}
		}
	}
	groups := make([]Group, 0, len(byKey))
	for _, key := range slices.Sorted(maps.Keys(byKey)) {
		groups = append(groups, byKey[key].group)
	}
	return groups, nil
}

// backfilledKey is the settings row that records a device's finished
// backfill.
func backfilledKey(serial string) string { return "bookLibraryBackfilled:" + serial }

// setBackfilled records whether the library holds every book on a device:
// true after a backfill walk finished, false when the drive goes away.
func setBackfilled(ctx context.Context, sqlDB *sql.DB, serial string, done bool) error {
	value := "false"
	if done {
		value = "true"
	}
	return db.NewQueries(sqlDB).SetSetting(ctx, db.SetSettingParams{Key: backfilledKey(serial), Value: value})
}

// Backfilled reports whether a backfill of the device has finished, so the
// library holds every book on it. Before that the books route finds the
// device's books by their files.
func Backfilled(ctx context.Context, sqlDB *sql.DB, serial string) (bool, error) {
	value, err := db.NewQueries(sqlDB).GetSetting(ctx, backfilledKey(serial))
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return value == "true", err
}

// likeEscaper escapes LIKE's wildcards and its escape character.
var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

// LikePattern is the lowercased LIKE pattern, with '\' escaping, that finds
// q anywhere in a column: what the books queries take as pattern.
func LikePattern(q string) string {
	return "%" + likeEscaper.Replace(strings.ToLower(q)) + "%"
}

package books

// cspell:ignore Tolkien Brontë Kindred

import (
	"bytes"
	"context"
	"database/sql"
	"math"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// libraryDB is an empty database with the schema applied.
func libraryDB(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	return dbtest.NewDB(t)
}

// testSerials are the devices the tests store books on.
var testSerials = []string{"", "USB-1", "USB-BOOKS"}

// listBooks runs ListBooks from its first page over testSerials, every book
// unless params names a pattern.
func listBooks(t *testing.T, q db.Querier, params db.ListBooksParams) []db.ListBooksRow {
	t.Helper()
	params.Serials = db.MarshalStringList(testSerials)
	params.AfterFirst = math.MinInt64
	if params.Pattern == "" {
		params.Pattern = "%"
	}
	if params.Limit == 0 {
		params.Limit = 1000
	}
	list, err := q.ListBooks(context.Background(), params)
	if err != nil {
		t.Fatal(err)
	}
	return list
}

// rows is every row, keyed by "serial:path".
func rows(t *testing.T, database *db.DatabaseSqlc) map[string]db.ListBooksRow {
	t.Helper()
	out := map[string]db.ListBooksRow{}
	for _, row := range listBooks(t, database.Queries, db.ListBooksParams{}) {
		out[row.DeviceSerial+":"+row.RelPath] = row
	}
	return out
}

func keys(m map[string]db.ListBooksRow) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	slices.Sort(out)
	return out
}

// countingFS counts Opens, so a test can tell a book was not read.
type countingFS struct {
	vfs.VFS
	opens atomic.Int64
}

func (c *countingFS) Open(ctx context.Context, p string) (vfs.File, error) {
	c.opens.Add(1)
	return c.VFS.Open(ctx, p)
}

func TestIndexBook(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	fsys := &countingFS{VFS: put(t, map[string][]byte{
		"books/fellowship.epub": epub3(t),
		"notes.txt":             []byte("not a book"),
	})}

	indexed, err := IndexBook(ctx, database.Db, fsys, "", "books/fellowship.epub")
	if err != nil || !indexed {
		t.Fatalf("IndexBook = %v, %v; want a row", indexed, err)
	}
	got := rows(t, database)[":books/fellowship.epub"]
	if got.Title != "The Fellowship of the Ring" || got.Authors != `["J. R. R. Tolkien"]` ||
		got.AuthorSort != "Tolkien, J. R. R." || got.Series != "The Lord of the Rings" || got.SeriesIndex != 1 ||
		got.Format != "epub" || got.CoverKind != "package" || got.ScannerVersion != ScannerVersion {
		t.Errorf("row = %+v", got)
	}

	// Unchanged: the row is current, so the book is not opened again.
	opens := fsys.opens.Load()
	indexed, err = IndexBook(ctx, database.Db, fsys, "", "books/fellowship.epub")
	if err != nil || indexed || fsys.opens.Load() != opens {
		t.Errorf("re-index unchanged = %v, %v with %d opens; want skipped", indexed, err, fsys.opens.Load()-opens)
	}

	// Not a book, and a missing book.
	if indexed, err := IndexBook(ctx, database.Db, fsys, "", "notes.txt"); err != nil || indexed {
		t.Errorf("IndexBook(notes.txt) = %v, %v", indexed, err)
	}
	if _, err := IndexBook(ctx, database.Db, fsys, "", "gone.pdf"); err == nil {
		t.Error("IndexBook(gone.pdf) succeeded")
	}
	if got := keys(rows(t, database)); !slices.Equal(got, []string{":books/fellowship.epub"}) {
		t.Errorf("rows = %v", got)
	}
}

// A changed book is read again, and ScannerVersion invalidates old rows.
func TestIndexBookRereadsChanged(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	fsys := put(t, map[string][]byte{"a.pdf": infoPDF("<< /Title (First) >>")})
	if _, err := IndexBook(ctx, database.Db, fsys, "", "a.pdf"); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, "a.pdf", bytes.NewReader(infoPDF("<< /Title (Second edition) >>")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if indexed, err := IndexBook(ctx, database.Db, fsys, "", "a.pdf"); err != nil || !indexed {
		t.Fatalf("IndexBook changed = %v, %v", indexed, err)
	}
	if got := rows(t, database)[":a.pdf"].Title; got != "Second edition" {
		t.Errorf("title = %q", got)
	}
}

func TestMoveAndDeletePath(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	fsys := put(t, map[string][]byte{
		"shelf/a.pdf":          infoPDF("<< /Title (A) >>"),
		"shelf/sub/b.epub":     epub3(t),
		"shelf2/c.pdf":         infoPDF("<< /Title (C) >>"),
		"jane/Jane Eyre.epub":  epub3(t),
		"jane/metadata.opf":    []byte(sidecarOPFDoc),
		"jane/cover.jpg":       []byte("JPEG"),
		"elsewhere/shelf.epub": epub3(t),
	})
	for _, p := range []string{"shelf/a.pdf", "shelf/sub/b.epub", "shelf2/c.pdf", "jane/Jane Eyre.epub", "elsewhere/shelf.epub"} {
		if _, err := IndexBook(ctx, database.Db, fsys, "", p); err != nil {
			t.Fatal(err)
		}
	}

	// A folder of books moves without a read; a sibling with a shared
	// prefix stays.
	moved, err := MovePath(ctx, database.Db, "", "shelf", "library/shelf")
	if err != nil || moved != 2 {
		t.Fatalf("MovePath(folder) = %d, %v", moved, err)
	}
	// A Calibre folder's sidecar cover moves with it.
	if _, err := MovePath(ctx, database.Db, "", "jane", "classics/jane"); err != nil {
		t.Fatal(err)
	}
	got := rows(t, database)
	want := []string{":classics/jane/Jane Eyre.epub", ":elsewhere/shelf.epub", ":library/shelf/a.pdf", ":library/shelf/sub/b.epub", ":shelf2/c.pdf"}
	if !slices.Equal(keys(got), want) {
		t.Fatalf("after move = %v, want %v", keys(got), want)
	}
	if jane := got[":classics/jane/Jane Eyre.epub"]; jane.CoverKind != "sidecar" || jane.CoverPath != "classics/jane/cover.jpg" {
		t.Errorf("sidecar cover = %q %q", jane.CoverKind, jane.CoverPath)
	}

	// A rename that is no longer a book, and a move to the trash, drop rows.
	if _, err := MovePath(ctx, database.Db, "", "shelf2/c.pdf", "shelf2/c.txt"); err != nil {
		t.Fatal(err)
	}
	if _, err := MovePath(ctx, database.Db, "", "elsewhere/shelf.epub", ".trash/x/shelf.epub"); err != nil {
		t.Fatal(err)
	}
	// A move onto a path already indexed replaces it.
	if _, err := MovePath(ctx, database.Db, "", "library/shelf/a.pdf", "library/shelf/sub/b.epub"); err != nil {
		t.Fatal(err)
	}
	want = []string{":classics/jane/Jane Eyre.epub", ":library/shelf/sub/b.epub"}
	if got := rows(t, database); !slices.Equal(keys(got), want) || got[":library/shelf/sub/b.epub"].Format != "pdf" {
		t.Fatalf("after renames = %v, want %v", keys(got), want)
	}

	// Deleting a folder drops everything under it.
	if n, err := DeletePath(ctx, database.Db, "", "library"); err != nil || n != 1 {
		t.Fatalf("DeletePath = %d, %v", n, err)
	}
	if got := keys(rows(t, database)); !slices.Equal(got, []string{":classics/jane/Jane Eyre.epub"}) {
		t.Errorf("after delete = %v", got)
	}
}

func TestDropDevice(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	fsys := put(t, map[string][]byte{"a.pdf": infoPDF("<< >>")})
	for _, serial := range []string{"", "USB-1"} {
		if _, err := IndexBook(ctx, database.Db, fsys, serial, "a.pdf"); err != nil {
			t.Fatal(err)
		}
	}
	if n, err := DropDevice(ctx, database.Db, "USB-1"); err != nil || n != 1 {
		t.Fatalf("DropDevice = %d, %v", n, err)
	}
	if got := keys(rows(t, database)); !slices.Equal(got, []string{":a.pdf"}) {
		t.Errorf("after unplug = %v", got)
	}
}

func TestBackfillDevice(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	files := map[string][]byte{"notes.txt": []byte("x"), "backups/old.pdf": infoPDF("<< >>")}
	for i := range 7 {
		files[filepath.ToSlash(filepath.Join("shelf", string(rune('a'+i))+".pdf"))] = infoPDF("<< >>")
	}
	fsys := &countingFS{VFS: put(t, files)}
	// Rows for a file that is gone and a path that is now a folder.
	for _, p := range []string{"gone.epub", "shelf"} {
		if err := database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial: "", RelPath: p, Format: "epub", Authors: "[]", Identifiers: "[]", ScannerVersion: ScannerVersion,
		}); err != nil {
			t.Fatal(err)
		}
	}

	res, err := BackfillDevice(ctx, database.Db, fsys, "")
	if err != nil {
		t.Fatal(err)
	}
	if want := (BackfillResult{Scanned: 7, Indexed: 7, Deleted: 2}); res != want {
		t.Errorf("first pass = %+v, want %+v", res, want)
	}
	if got := len(rows(t, database)); got != 7 {
		t.Errorf("rows = %d, want 7", got)
	}

	// A second pass opens nothing; a deleted file's row goes.
	if err := fsys.Delete(ctx, "shelf/a.pdf", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	fsys.opens.Store(0)
	res, err = BackfillDevice(ctx, database.Db, fsys, "")
	if err != nil {
		t.Fatal(err)
	}
	if want := (BackfillResult{Scanned: 6, Unchanged: 6, Deleted: 1}); res != want || fsys.opens.Load() != 0 {
		t.Errorf("second pass = %+v with %d opens, want %+v and none", res, fsys.opens.Load(), want)
	}
}

// A walk that does not finish deletes nothing.
func TestDeviceScanIncompleteKeepsRows(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	fsys := put(t, map[string][]byte{"a.pdf": infoPDF("<< >>")})
	if _, err := IndexBook(ctx, database.Db, fsys, "", "a.pdf"); err != nil {
		t.Fatal(err)
	}
	scan, err := NewDeviceScan(ctx, database.Db, fsys, "")
	if err != nil {
		t.Fatal(err)
	}
	if res, err := scan.Finish(ctx, false); err != nil || res.Deleted != 0 {
		t.Fatalf("Finish(false) = %+v, %v", res, err)
	}
	if len(rows(t, database)) != 1 {
		t.Error("an unfinished walk dropped a row")
	}
}

func TestLibraryQueries(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	q := database.Queries
	for _, b := range []db.UpsertBookParams{
		{RelPath: "a.epub", Format: "epub", Title: "The Hobbit", SortTitle: "Hobbit, The", Authors: `["J. R. R. Tolkien"]`, AuthorSort: "Tolkien, J. R. R.", CoverKind: "package"},
		{RelPath: "b.pdf", Format: "pdf", Title: "Kindred", SortTitle: "Kindred", Authors: `["Octavia E. Butler"]`, AuthorSort: "Butler, Octavia E.", Series: "Standalone"},
		{RelPath: "c.epub", Format: "epub", Title: "100% Done_", SortTitle: "100% Done_", Authors: `["j. r. r. tolkien", "Octavia E. Butler"]`, AuthorSort: "Tolkien", Series: "standalone"},
	} {
		b.Identifiers = "[]"
		if err := q.UpsertBook(ctx, b); err != nil {
			t.Fatal(err)
		}
	}
	titles := func(params db.ListBooksParams) []string {
		t.Helper()
		out := []string{}
		for _, b := range listBooks(t, q, params) {
			out = append(out, b.Title)
		}
		return out
	}
	for name, tc := range map[string]struct {
		params db.ListBooksParams
		want   []string
	}{
		"title":         {db.ListBooksParams{Sort: "title"}, []string{"100% Done_", "The Hobbit", "Kindred"}},
		"author":        {db.ListBooksParams{Sort: "author"}, []string{"Kindred", "100% Done_", "The Hobbit"}},
		"added":         {db.ListBooksParams{Sort: "added"}, []string{"100% Done_", "Kindred", "The Hobbit"}},
		"author query":  {db.ListBooksParams{Pattern: LikePattern("TOLKIEN"), Sort: "title"}, []string{"100% Done_", "The Hobbit"}},
		"series query":  {db.ListBooksParams{Pattern: LikePattern("standalone"), Sort: "title"}, []string{"100% Done_", "Kindred"}},
		"literal %":     {db.ListBooksParams{Pattern: LikePattern("0% d"), Sort: "title"}, []string{"100% Done_"}},
		"literal _":     {db.ListBooksParams{Pattern: LikePattern("e_"), Sort: "title"}, []string{"100% Done_"}},
		"format filter": {db.ListBooksParams{Format: "pdf"}, []string{"Kindred"}},
	} {
		if got := titles(tc.params); !slices.Equal(got, tc.want) {
			t.Errorf("%s = %v, want %v", name, got, tc.want)
		}
	}

	serials := db.MarshalStringList(testSerials)
	authors, err := q.ListBookAuthors(ctx, db.ListBookAuthorsParams{Serials: serials})
	if err != nil {
		t.Fatal(err)
	}
	if len(authors) != 2 || authors[0].Name != "J. R. R. Tolkien" || authors[0].BookCount != 2 || authors[0].CoverRelPath != "a.epub" ||
		authors[1].Name != "Octavia E. Butler" || authors[1].BookCount != 2 || authors[1].CoverRelPath != "" {
		t.Errorf("authors = %+v", authors)
	}
	series, err := q.ListBookSeries(ctx, db.ListBookSeriesParams{Serials: serials})
	if err != nil {
		t.Fatal(err)
	}
	if len(series) != 1 || series[0].BookCount != 2 || series[0].Name != "Standalone" {
		t.Errorf("series = %+v", series)
	}
	if none, err := q.ListBookSeries(ctx, db.ListBookSeriesParams{Serials: db.MarshalStringList([]string{"OTHER"})}); err != nil || len(none) != 0 {
		t.Errorf("series on another drive = %+v, %v", none, err)
	}
}

// usbOnly presents one USB drive with a serial, rooted at a temp dir.
type usbOnly struct{ mountPoint, serial string }

func (d usbOnly) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "USB", MountPoint: d.mountPoint, UsbInfo: serialUSB{serial: d.serial}}}, nil
}

type serialUSB struct {
	storageutil.UsbDevice
	serial string
}

func (u serialUSB) GetSerial() string { return u.serial }

// A book the account cannot read is neither listed nor counted.
func TestListLibraryAccess(t *testing.T) {
	t.Parallel()
	database := libraryDB(t)
	ctx := context.Background()
	const serial = "USB-BOOKS"
	for _, p := range []string{"shared/a.pdf", "shared/b.pdf", "private/c.pdf"} {
		if err := database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial: serial, RelPath: p, Format: "pdf", Title: p, SortTitle: p, Authors: "[]", Identifiers: "[]",
		}); err != nil {
			t.Fatal(err)
		}
	}
	// The same path on the internal drive is not reached by a USB grant.
	if err := database.Queries.UpsertBook(ctx, db.UpsertBookParams{
		RelPath: "shared/a.pdf", Format: "pdf", Title: "internal", SortTitle: "internal", Authors: "[]", Identifiers: "[]",
	}); err != nil {
		t.Fatal(err)
	}

	admin, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	mountPoint := t.TempDir()
	if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "reader", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		DeviceSerial: serial, RelPath: "shared", UserID: sql.NullInt64{Int64: user.ID, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	member, err := accessutil.Load(accessutil.LoadParams{
		Ctx: ctx, Database: database, Principal: accessutil.Principal{UserID: user.ID},
		Storage: storageutil.NewStorageService(usbOnly{mountPoint: mountPoint, serial: serial}),
	})
	if err != nil {
		t.Fatal(err)
	}

	list := func(access accessutil.Access, cursor string, limit int) ListLibraryResult {
		t.Helper()
		res, err := ListLibrary(ctx, ListLibraryParams{DB: database.Db, Access: access, Serials: testSerials, Cursor: cursor, Limit: limit})
		if err != nil {
			t.Fatal(err)
		}
		return res
	}
	paths := func(res ListLibraryResult) []string {
		out := []string{}
		for _, b := range res.Books {
			out = append(out, b.DeviceSerial+":"+b.RelPath)
		}
		return out
	}
	if res := list(admin.Access, "", 0); len(res.Books) != 4 || res.NextCursor != "" {
		t.Errorf("admin = %v %q", paths(res), res.NextCursor)
	}
	if res := list(member.Access, "", 0); !slices.Equal(paths(res), []string{serial + ":shared/a.pdf", serial + ":shared/b.pdf"}) {
		t.Errorf("member = %v", paths(res))
	}
	// A book the member cannot read is skipped, not counted against a page.
	first := list(member.Access, "", 1)
	if !slices.Equal(paths(first), []string{serial + ":shared/a.pdf"}) || first.NextCursor == "" {
		t.Fatalf("member page 1 = %v %q", paths(first), first.NextCursor)
	}
	if second := list(member.Access, first.NextCursor, 1); !slices.Equal(paths(second), []string{serial + ":shared/b.pdf"}) || second.NextCursor != "" {
		t.Errorf("member page 2 = %v %q", paths(second), second.NextCursor)
	}
	for name, params := range map[string]ListLibraryParams{
		"sort":           {Sort: "bogus"},
		"status":         {Status: "bogus"},
		"cursor":         {Cursor: "!!"},
		"cursor of sort": {Cursor: first.NextCursor, Sort: SortAdded},
	} {
		params.DB, params.Access, params.Serials = database.Db, admin.Access, testSerials
		if _, err := ListLibrary(ctx, params); err == nil {
			t.Errorf("bad %s: no error", name)
		}
	}
}

func TestBookFromRow(t *testing.T) {
	t.Parallel()
	got := bookFromRow(db.BookLibrary{
		RelPath: "a.epub", Format: "epub", Authors: `["A & B"]`, Identifiers: `["isbn:1"]`,
		CoverKind: "sidecar", CoverPath: "cover.jpg", Mtime: 10,
	})
	want := Book{
		RelPath: "a.epub", Format: FormatEPUB, Authors: []string{"A & B"}, Identifiers: []string{"isbn:1"},
		Cover: Cover{Kind: CoverSidecar, Path: "cover.jpg"}, ModTime: time.Unix(10, 0).UTC(),
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got  %+v\nwant %+v", got, want)
	}
	if jsonList([]string{"A & B"}) != `["A & B"]` || jsonList(nil) != "[]" {
		t.Error("jsonList escapes HTML or encodes nil as null")
	}
}

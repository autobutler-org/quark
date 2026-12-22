package books_test

// cspell:ignore Tolkien Kindred Earthsea Atuan Moby mobi

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// library is a books router over the internal drive and a migrated database.
type library struct {
	t         *testing.T
	database  *db.DatabaseSqlc
	fsys      vfs.VFS
	registry  vfs.Registry
	filesDir  string
	engine    *gin.Engine
	principal accessutil.Principal
}

func newLibrary(t *testing.T) *library {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(systemDevice{})
	fsys := vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	l := &library{t: t, database: dbtest.NewDB(t), fsys: fsys, registry: registry, filesDir: filesDir, principal: accessutil.System}
	l.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return l.principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{Database: l.database, Storage: svc, VFSRegistry: registry})),
	)
	return l
}

// write puts a placeholder book file at rel.
func (l *library) write(rel string) {
	l.t.Helper()
	full := filepath.Join(l.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		l.t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte("book"), 0o644); err != nil {
		l.t.Fatal(err)
	}
}

// backfill indexes the internal drive, which marks it backfilled.
func (l *library) backfill() {
	l.t.Helper()
	if _, err := books.BackfillDevice(context.Background(), l.database.Db, l.fsys, ""); err != nil {
		l.t.Fatal(err)
	}
}

// get answers path with 200 and decodes the body into out, returning the
// next-page cursor.
func (l *library) get(path string, out any) string {
	l.t.Helper()
	w := doGet(l.engine, path)
	if w.Code != http.StatusOK {
		l.t.Fatalf("GET %s = %d %s", path, w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
		l.t.Fatal(err)
	}
	return w.Header().Get(books.NextCursorHeader)
}

func (l *library) titles(path string) []string {
	l.t.Helper()
	var list []books.BookJSON
	l.get(path, &list)
	out := []string{}
	for _, b := range list {
		out = append(out, b.Title)
	}
	return out
}

// seed indexes four books, in this order, and gives them metadata:
// "The Hobbit", "Kindred", "A Wizard of Earthsea" and "The Tombs of Atuan".
func seed(t *testing.T, l *library) {
	t.Helper()
	ctx := context.Background()
	rows := []db.UpsertBookParams{
		{RelPath: "hobbit.epub", Format: "epub", Title: "The Hobbit", SortTitle: "Hobbit, The", Authors: `["J. R. R. Tolkien"]`, AuthorSort: "Tolkien, J. R. R.", CoverKind: "package", CoverPath: "cover.jpg"},
		{RelPath: "kindred.pdf", Format: "pdf", Title: "Kindred", SortTitle: "Kindred", Authors: `["Octavia E. Butler"]`, AuthorSort: "Butler, Octavia E."},
		{RelPath: "earthsea/wizard.epub", Format: "epub", Title: "A Wizard of Earthsea", SortTitle: "Wizard of Earthsea, A", Authors: `["Ursula K. Le Guin"]`, AuthorSort: "Le Guin, Ursula K.", Series: "Earthsea", SeriesIndex: 1},
		{RelPath: "earthsea/tombs.epub", Format: "epub", Title: "The Tombs of Atuan", SortTitle: "Tombs of Atuan, The", Authors: `["ursula k. le guin"]`, AuthorSort: "Le Guin, Ursula K.", Series: "earthsea", SeriesIndex: 2, CoverKind: "package", CoverPath: "c.jpg"},
	}
	upsert := func() {
		t.Helper()
		for _, row := range rows {
			row.Identifiers = "[]"
			if err := l.database.Queries.UpsertBook(ctx, row); err != nil {
				t.Fatal(err)
			}
		}
	}
	// The rows go in first, so the books' ids follow this order. The
	// backfill reads the placeholder files, keeping each id, and the
	// metadata goes back over what it read.
	upsert()
	for i, row := range rows {
		l.write(row.RelPath)
		fi, err := os.Stat(filepath.Join(l.filesDir, filepath.FromSlash(row.RelPath)))
		if err != nil {
			t.Fatal(err)
		}
		rows[i].Size, rows[i].Mtime = fi.Size(), fi.ModTime().Unix()
	}
	l.backfill()
	upsert()
}

func TestListBooks_SortsAndFilters(t *testing.T) {
	l := newLibrary(t)
	seed(t, l)
	ctx := context.Background()
	user, err := l.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "reader", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	// Kindred was read first, the Hobbit last; the Tombs are finished.
	start := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	for i, save := range []db.SaveReadingPlaceParams{
		{RelPath: "kindred.pdf", Progress: 0.4},
		{RelPath: "earthsea/tombs.epub", Progress: 1, Finished: true},
		{RelPath: "hobbit.epub", Progress: 0.1},
	} {
		save.UserID, save.Now = user.ID, start.Add(time.Duration(i)*time.Hour)
		if _, err := l.database.Queries.SaveReadingPlace(ctx, save); err != nil {
			t.Fatal(err)
		}
	}
	l.principal = accessutil.Principal{UserID: user.ID, IsAdmin: true}

	for path, want := range map[string][]string{
		"/api/v0/books":                 {"The Hobbit", "Kindred", "The Tombs of Atuan", "A Wizard of Earthsea"},
		"/api/v0/books?sort=title":      {"The Hobbit", "Kindred", "The Tombs of Atuan", "A Wizard of Earthsea"},
		"/api/v0/books?sort=author":     {"Kindred", "The Tombs of Atuan", "A Wizard of Earthsea", "The Hobbit"},
		"/api/v0/books?sort=added":      {"The Tombs of Atuan", "A Wizard of Earthsea", "Kindred", "The Hobbit"},
		"/api/v0/books?sort=recent":     {"The Hobbit", "The Tombs of Atuan", "Kindred", "A Wizard of Earthsea"},
		"/api/v0/books?q=EARTHSEA":      {"The Tombs of Atuan", "A Wizard of Earthsea"},
		"/api/v0/books?q=butler":        {"Kindred"},
		"/api/v0/books?q=100%25":        {},
		"/api/v0/books?format=pdf":      {"Kindred"},
		"/api/v0/books?status=unread":   {"A Wizard of Earthsea"},
		"/api/v0/books?status=reading":  {"The Hobbit", "Kindred"},
		"/api/v0/books?status=finished": {"The Tombs of Atuan"},
	} {
		if got := l.titles(path); !slices.Equal(got, want) {
			t.Errorf("%s = %v, want %v", path, got, want)
		}
	}

	var list []books.BookJSON
	l.get("/api/v0/books?q=kindred", &list)
	if len(list) != 1 {
		t.Fatalf("kindred = %+v", list)
	}
	got := list[0]
	if got.RelPath != "kindred.pdf" || got.FileName != "kindred.pdf" || got.Type != "pdf" || got.Format != "pdf" ||
		!slices.Equal(got.Authors, []string{"Octavia E. Butler"}) || got.HasCover || got.Progress != 0.4 || got.Finished ||
		got.LastRead != start.Format(time.RFC3339) || got.Size != 4 || got.MTime == 0 {
		t.Errorf("kindred = %+v", got)
	}

	// Another account has no reading state of its own.
	l.principal = accessutil.System
	if got := l.titles("/api/v0/books?status=unread"); len(got) != 4 {
		t.Errorf("another account's unread = %v", got)
	}

	for _, bad := range []string{"sort=bogus", "status=bogus", "format=bogus", "limit=0", "limit=501", "limit=x", "cursor=nope"} {
		if w := doGet(l.engine, "/api/v0/books?"+bad); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", bad, w.Code)
		}
	}
}

// Paging with a cursor walks every book once, in order, for every sort.
func TestListBooks_Paging(t *testing.T) {
	l := newLibrary(t)
	seed(t, l)
	for _, sort := range []string{"title", "author", "added", "recent"} {
		want := l.titles("/api/v0/books?sort=" + sort)
		got := []string{}
		cursor := ""
		for page := 0; ; page++ {
			if page > len(want) {
				t.Fatalf("%s: more pages than books", sort)
			}
			var list []books.BookJSON
			cursor = l.get("/api/v0/books?limit=3&sort="+sort+"&cursor="+cursor, &list)
			for _, b := range list {
				got = append(got, b.Title)
			}
			if cursor == "" {
				break
			}
		}
		if !slices.Equal(got, want) {
			t.Errorf("%s pages = %v, want %v", sort, got, want)
		}
	}
	if w := doGet(l.engine, "/api/v0/books?limit=1&sort=title"); w.Header().Get(books.NextCursorHeader) == "" {
		t.Fatal("no cursor")
	} else if w := doGet(l.engine, "/api/v0/books?sort=added&cursor="+w.Header().Get(books.NextCursorHeader)); w.Code != http.StatusBadRequest {
		t.Errorf("a title cursor under added = %d, want 400", w.Code)
	}
}

func TestListBookGroups(t *testing.T) {
	l := newLibrary(t)
	seed(t, l)
	var authors []books.GroupJSON
	l.get("/api/v0/books/authors", &authors)
	want := []books.GroupJSON{
		{Name: "J. R. R. Tolkien", BookCount: 1, Cover: &books.CoverRefJSON{BookRefJSON: books.BookRefJSON{RelPath: "hobbit.epub"}}},
		{Name: "Octavia E. Butler", BookCount: 1},
		{Name: "Ursula K. Le Guin", BookCount: 2, Cover: &books.CoverRefJSON{BookRefJSON: books.BookRefJSON{RelPath: "earthsea/tombs.epub"}}},
	}
	if !groupsEqual(authors, want) {
		t.Errorf("authors = %s", groupsString(authors))
	}
	var series []books.GroupJSON
	l.get("/api/v0/books/series", &series)
	if !groupsEqual(series, []books.GroupJSON{{Name: "Earthsea", BookCount: 2, Cover: &books.CoverRefJSON{BookRefJSON: books.BookRefJSON{RelPath: "earthsea/tombs.epub"}}}}) {
		t.Errorf("series = %s", groupsString(series))
	}
}

// Before the first backfill a book is listed from its file, titled from its
// name; it has no authors or series yet.
func TestListBooks_BeforeBackfill(t *testing.T) {
	l := newLibrary(t)
	l.write("shelf/Moby Dick.epub")
	l.write("shelf/Notes.pdf")
	var list []books.BookJSON
	l.get("/api/v0/books?format=epub&q=moby", &list)
	if len(list) != 1 || list[0].Title != "Moby Dick" || list[0].Format != "epub" || list[0].RelPath != "shelf/Moby Dick.epub" {
		t.Errorf("before backfill = %+v", list)
	}
	if got := l.titles("/api/v0/books?status=reading"); len(got) != 0 {
		t.Errorf("reading before backfill = %v", got)
	}
	var authors []books.GroupJSON
	l.get("/api/v0/books/authors", &authors)
	if len(authors) != 0 {
		t.Errorf("authors before backfill = %v", authors)
	}

	l.backfill()
	if got := l.titles("/api/v0/books"); !slices.Equal(got, []string{"Moby Dick", "Notes"}) {
		t.Errorf("after backfill = %v", got)
	}
}

func groupsEqual(a, b []books.GroupJSON) bool {
	return groupsString(a) == groupsString(b)
}

func groupsString(groups []books.GroupJSON) string {
	data, _ := json.Marshal(groups)
	return string(data)
}

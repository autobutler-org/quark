package books_test

// cspell:ignore Earthsea Atuan

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

const collectionsURL = "/api/v1/books/collections"

// shelves is the seeded library with two readers who can read earthsea/
// and nothing else.
type shelves struct {
	*library
	alice, bob accessutil.Principal
}

func newShelves(t *testing.T) shelves {
	t.Helper()
	l := newLibrary(t)
	seed(t, l)
	alice := testkit.CreateUser(t, l.database, "alice")
	bob := testkit.CreateUser(t, l.database, "bob")
	for _, id := range []int64{alice.ID, bob.ID} {
		testkit.GrantPathAccess(t, l.database, id, "earthsea", accessutil.Read)
	}
	s := shelves{library: l, alice: accessutil.Principal{UserID: alice.ID}, bob: accessutil.Principal{UserID: bob.ID}}
	s.principal = s.alice
	return s
}

func (s shelves) do(method, path, body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(s.engine, method, path, body)
}

// expect sends a request that has to answer want and decodes its body into
// out, when out is not nil.
func (s shelves) expect(want int, method, path, body string, out any) {
	s.t.Helper()
	w := s.do(method, path, body)
	if w.Code != want {
		s.t.Fatalf("%s %s = %d %s, want %d", method, path, w.Code, w.Body.String(), want)
	}
	if out != nil {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			s.t.Fatal(err)
		}
	}
}

func (s shelves) create(name string) books.CollectionJSON {
	s.t.Helper()
	var c books.CollectionJSON
	s.expect(http.StatusCreated, http.MethodPost, collectionsURL, fmt.Sprintf(`{"name":%q}`, name), &c)
	return c
}

func (s shelves) list() []books.CollectionJSON {
	s.t.Helper()
	var list []books.CollectionJSON
	s.expect(http.StatusOK, http.MethodGet, collectionsURL, "", &list)
	return list
}

// booksBody names books on the internal drive.
func booksBody(paths ...string) string {
	refs := []string{}
	for _, p := range paths {
		refs = append(refs, fmt.Sprintf(`{"relPath":%q}`, p))
	}
	return `{"books":[` + strings.Join(refs, ",") + `]}`
}

func booksURL(id int64) string { return fmt.Sprintf("%s/%d/books", collectionsURL, id) }

// paths lists the relPaths of the books in a collection, in its order.
func (s shelves) paths(id int64) []string {
	s.t.Helper()
	var list []books.BookJSON
	s.expect(http.StatusOK, http.MethodGet, booksURL(id), "", &list)
	out := []string{}
	for _, b := range list {
		out = append(out, b.RelPath)
	}
	return out
}

func TestCollections_RoundTrip(t *testing.T) {
	t.Parallel()
	s := newShelves(t)
	if got := s.list(); len(got) != 0 {
		t.Fatalf("collections with none made = %+v", got)
	}
	club := s.create("  Book club ")
	if club.Name != "Book club" || club.BookCount != 0 || club.Cover != nil || club.CreatedAt == "" {
		t.Errorf("created = %+v, want an empty, trimmed Book club", club)
	}
	s.create("A holiday")

	var added books.CollectionJSON
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("earthsea/wizard.epub", "earthsea/tombs.epub"), &added)
	// Tombs has a cover and Wizard has none.
	if added.BookCount != 2 || added.Cover == nil || added.Cover.RelPath != "earthsea/tombs.epub" {
		t.Errorf("after the add = %+v, want 2 books with the Tombs cover", added)
	}
	// Adding a book again keeps its place.
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("earthsea/wizard.epub"), &added)
	if added.BookCount != 2 {
		t.Errorf("after adding again = %+v, want still 2", added)
	}
	if got := s.paths(club.ID); !slices.Equal(got, []string{"earthsea/tombs.epub", "earthsea/wizard.epub"}) {
		t.Errorf("books = %v", got)
	}
	var shape []books.BookJSON
	s.expect(http.StatusOK, http.MethodGet, booksURL(club.ID), "", &shape)
	if shape[0].Title != "The Tombs of Atuan" || shape[0].Format != "epub" || !shape[0].HasCover || shape[0].Series != "earthsea" {
		t.Errorf("book shape = %+v", shape[0])
	}

	// By name without case: "A holiday" before "Book club".
	if got := s.list(); len(got) != 2 || got[0].Name != "A holiday" || got[1].ID != club.ID || got[1].BookCount != 2 {
		t.Errorf("collections = %+v", got)
	}

	var renamed books.CollectionJSON
	s.expect(http.StatusOK, http.MethodPatch, fmt.Sprintf("%s/%d", collectionsURL, club.ID), `{"name":"Reading circle"}`, &renamed)
	if renamed.Name != "Reading circle" || renamed.BookCount != 2 || renamed.CreatedAt != club.CreatedAt {
		t.Errorf("renamed = %+v", renamed)
	}

	var removed books.CollectionJSON
	s.expect(http.StatusOK, http.MethodDelete, booksURL(club.ID), booksBody("earthsea/tombs.epub", "kindred.pdf"), &removed)
	if removed.BookCount != 1 || removed.Cover != nil {
		t.Errorf("after the removal = %+v, want 1 book and no cover", removed)
	}

	s.expect(http.StatusNoContent, http.MethodDelete, fmt.Sprintf("%s/%d", collectionsURL, club.ID), "", nil)
	s.expect(http.StatusNotFound, http.MethodDelete, fmt.Sprintf("%s/%d", collectionsURL, club.ID), "", nil)
	s.expect(http.StatusNotFound, http.MethodGet, booksURL(club.ID), "", nil)
	if got := s.list(); len(got) != 1 || got[0].Name != "A holiday" {
		t.Errorf("collections after the delete = %+v", got)
	}
	// The books themselves are untouched.
	for _, rel := range []string{"earthsea/wizard.epub", "earthsea/tombs.epub"} {
		if _, err := s.fsys.Stat(context.Background(), rel); err != nil {
			t.Errorf("%s after the collection's delete: %v", rel, err)
		}
	}
}

func TestCollections_ArePerUser(t *testing.T) {
	t.Parallel()
	s := newShelves(t)
	club := s.create("Book club")
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("earthsea/wizard.epub"), nil)

	s.principal = s.bob
	if got := s.list(); len(got) != 0 {
		t.Errorf("bob lists %+v, want none", got)
	}
	one := fmt.Sprintf("%s/%d", collectionsURL, club.ID)
	for _, req := range []struct{ method, path, body string }{
		{http.MethodGet, booksURL(club.ID), ""},
		{http.MethodPatch, one, `{"name":"Mine now"}`},
		{http.MethodPost, booksURL(club.ID), booksBody("earthsea/tombs.epub")},
		{http.MethodDelete, booksURL(club.ID), booksBody("earthsea/wizard.epub")},
		{http.MethodDelete, one, ""},
	} {
		s.expect(http.StatusNotFound, req.method, req.path, req.body, nil)
	}
	// The same name is free to another account.
	bobs := s.create("Book club")

	s.principal = s.alice
	if got := s.list(); len(got) != 1 || got[0].ID != club.ID || got[0].Name != "Book club" || got[0].BookCount != 1 {
		t.Errorf("alice's collections after bob's tries = %+v", got)
	}
	if got := s.paths(club.ID); !slices.Equal(got, []string{"earthsea/wizard.epub"}) {
		t.Errorf("alice's books after bob's tries = %v", got)
	}
	s.expect(http.StatusNotFound, http.MethodGet, booksURL(bobs.ID), "", nil)
}

func TestCollections_LeaveOutUnreadableBooks(t *testing.T) {
	t.Parallel()
	s := newShelves(t)
	club := s.create("Book club")
	// A book alice cannot read, a file that is not a book and one that is
	// not there are refused, and nothing in the request is added.
	for _, body := range []string{
		booksBody("earthsea/wizard.epub", "hobbit.epub"),
		booksBody("earthsea/notes.txt"),
		booksBody("earthsea/missing.epub"),
		booksBody("earthsea"),
	} {
		s.expect(http.StatusNotFound, http.MethodPost, booksURL(club.ID), body, nil)
	}
	if got := s.paths(club.ID); len(got) != 0 {
		t.Errorf("books after refused adds = %v", got)
	}

	// A book she could read when she added it stays in the table and is left
	// out of every answer once she cannot.
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("earthsea/wizard.epub"), nil)
	testkit.GrantPathAccess(t, s.database, s.alice.UserID, "hobbit.epub", accessutil.Read)
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("hobbit.epub"), nil)
	if got := s.list(); got[0].BookCount != 2 || got[0].Cover == nil || got[0].Cover.RelPath != "hobbit.epub" {
		t.Errorf("with the hobbit readable = %+v", got[0])
	}
	if _, err := s.database.Queries.DeleteUserPathAccess(context.Background(), db.DeleteUserPathAccessParams{
		UserID: sql.NullInt64{Int64: s.alice.UserID, Valid: true}, RelPath: "hobbit.epub",
	}); err != nil {
		t.Fatal(err)
	}
	if got := s.list(); got[0].BookCount != 1 || got[0].Cover != nil {
		t.Errorf("with the hobbit unreadable = %+v, want 1 book and no cover", got[0])
	}
	if got := s.paths(club.ID); !slices.Equal(got, []string{"earthsea/wizard.epub"}) {
		t.Errorf("books with the hobbit unreadable = %v", got)
	}
	n, err := s.database.Queries.CountBookCollectionItems(context.Background(), club.ID)
	if err != nil || n != 2 {
		t.Errorf("stored items = %d, %v; want the unreadable one kept", n, err)
	}
}

func TestCollections_FollowAMovedBook(t *testing.T) {
	t.Parallel()
	s := newShelves(t)
	club := s.create("Book club")
	s.expect(http.StatusOK, http.MethodPost, booksURL(club.ID), booksBody("earthsea/wizard.epub", "earthsea/tombs.epub"), nil)
	s.principal = s.bob
	bobs := s.create("Wizards")
	s.expect(http.StatusOK, http.MethodPost, booksURL(bobs.ID), booksBody("earthsea/wizard.epub"), nil)

	ctx := context.Background()
	bus, _ := testkit.NewEventBus(t)
	if err := files.MoveFile(files.MoveFileParams{
		Ctx: ctx, Registry: s.registry, EventBus: bus, Database: s.database,
		OldFilePath: "earthsea/wizard.epub", NewFilePath: "earthsea/a-wizard.epub",
	}); err != nil {
		t.Fatal(err)
	}
	// The ingestion pipeline moves the library row; it does not run here.
	if _, err := books.MovePath(ctx, s.database.Db, "", "earthsea/wizard.epub", "earthsea/a-wizard.epub"); err != nil {
		t.Fatal(err)
	}
	if got := s.paths(bobs.ID); !slices.Equal(got, []string{"earthsea/a-wizard.epub"}) {
		t.Errorf("bob's books after the rename = %v", got)
	}
	s.principal = s.alice
	// Added together, so by path.
	if got := s.paths(club.ID); !slices.Equal(got, []string{"earthsea/a-wizard.epub", "earthsea/tombs.epub"}) {
		t.Errorf("alice's books after the rename = %v", got)
	}

	// A folder move carries every book under it; a book the collection
	// already holds at the destination is not doubled.
	if _, err := s.database.Queries.AddBookCollectionItem(ctx, db.AddBookCollectionItemParams{
		CollectionID: club.ID, RelPath: "shelf/tombs.epub",
	}); err != nil {
		t.Fatal(err)
	}
	if err := reading.MovePath(ctx, s.database.Queries, "", "earthsea", "", "shelf"); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"shelf/a-wizard.epub", "shelf/tombs.epub"} {
		if n, err := s.database.Queries.RemoveBookCollectionItem(ctx, db.RemoveBookCollectionItemParams{
			CollectionID: bobs.ID, RelPath: rel,
		}); err != nil || (n == 1) != (rel == "shelf/a-wizard.epub") {
			t.Errorf("bob's item at %s after the folder move: %d, %v", rel, n, err)
		}
	}
	if n, err := s.database.Queries.CountBookCollectionItems(ctx, club.ID); err != nil || n != 2 {
		t.Errorf("alice's items after the folder move = %d, %v; want 2", n, err)
	}

	// A deleted book goes from every collection.
	if err := reading.DeleteUnder(ctx, s.database.Queries, "", "shelf/tombs.epub"); err != nil {
		t.Fatal(err)
	}
	if n, err := s.database.Queries.CountBookCollectionItems(ctx, club.ID); err != nil || n != 1 {
		t.Errorf("items after the delete = %d, %v; want 1", n, err)
	}
}

func TestCollections_Limits(t *testing.T) {
	t.Parallel()
	s := newShelves(t)
	for _, body := range []string{
		`{"name":""}`,
		`{"name":"   "}`,
		`{"name":"tab\there"}`,
		fmt.Sprintf(`{"name":%q}`, strings.Repeat("a", books.MaxCollectionNameChars+1)),
		`not json`,
	} {
		s.expect(http.StatusBadRequest, http.MethodPost, collectionsURL, body, nil)
	}
	// The bound is characters, not bytes.
	long := s.create(strings.Repeat("é", books.MaxCollectionNameChars))
	other := s.create("Other")
	s.expect(http.StatusConflict, http.MethodPost, collectionsURL, `{"name":"other"}`, nil)
	s.expect(http.StatusConflict, http.MethodPatch, fmt.Sprintf("%s/%d", collectionsURL, other.ID), fmt.Sprintf(`{"name":%q}`, long.Name), nil)
	s.expect(http.StatusBadRequest, http.MethodPatch, fmt.Sprintf("%s/%d", collectionsURL, other.ID), `{"name":""}`, nil)
	// Renaming a collection to its own name in another case is no clash.
	s.expect(http.StatusOK, http.MethodPatch, fmt.Sprintf("%s/%d", collectionsURL, other.ID), `{"name":"OTHER"}`, nil)

	ctx := context.Background()
	for i := 2; i < books.MaxCollections; i++ {
		if _, err := s.database.Queries.CreateBookCollection(ctx, db.CreateBookCollectionParams{
			UserID: s.alice.UserID, Name: fmt.Sprintf("Shelf %d", i),
		}); err != nil {
			t.Fatal(err)
		}
	}
	s.expect(http.StatusConflict, http.MethodPost, collectionsURL, `{"name":"One too many"}`, nil)
	s.principal = s.bob
	s.create("One too many")

	// Books: 1 to 500 a request, 1,000 a collection.
	s.principal = s.alice
	s.expect(http.StatusBadRequest, http.MethodPost, booksURL(other.ID), `{"books":[]}`, nil)
	many := make([]string, books.MaxCollectionBooksPerRequest+1)
	for i := range many {
		many[i] = fmt.Sprintf("earthsea/%d.epub", i)
	}
	s.expect(http.StatusBadRequest, http.MethodPost, booksURL(other.ID), booksBody(many...), nil)
	s.expect(http.StatusBadRequest, http.MethodDelete, booksURL(other.ID), booksBody(many...), nil)
	s.expect(http.StatusBadRequest, http.MethodPost, booksURL(other.ID), `{"books":[{"relPath":""}]}`, nil)
	for i := 1; i < books.MaxCollectionBooks; i++ {
		if _, err := s.database.Queries.AddBookCollectionItem(ctx, db.AddBookCollectionItemParams{
			CollectionID: other.ID, RelPath: fmt.Sprintf("gone/%d.epub", i),
		}); err != nil {
			t.Fatal(err)
		}
	}
	s.expect(http.StatusOK, http.MethodPost, booksURL(other.ID), booksBody("earthsea/wizard.epub"), nil)
	// A book already in it still answers at the limit; a new one does not,
	// and the request adds nothing.
	s.expect(http.StatusOK, http.MethodPost, booksURL(other.ID), booksBody("earthsea/wizard.epub"), nil)
	s.expect(http.StatusConflict, http.MethodPost, booksURL(other.ID), booksBody("earthsea/tombs.epub"), nil)
	if got := s.paths(other.ID); !slices.Equal(got, []string{"earthsea/wizard.epub"}) {
		t.Errorf("books at the limit = %v", got)
	}
}

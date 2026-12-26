// cspell:ignore epubcfi

package reading_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/google/uuid"
)

const (
	bookmarkID  = "6f1c2a40-0d2b-4c55-9a51-0b7c1d6e2f01"
	highlightID = "6f1c2a40-0d2b-4c55-9a51-0b7c1d6e2f02"
	marksURL    = "/api/v1/reading/annotations/"
	listNovel   = "/api/v1/reading/annotations?relPath=shared/novel.epub"
)

// markBody is a highlight on the novel at progress, with a note.
func markBody(relPath string, progress float64, note string) string {
	return fmt.Sprintf(`{"relPath":%q,"kind":"highlight","startLocator":"epubcfi(/6/4!/4/2,/1:0)","endLocator":"epubcfi(/6/4!/4/2,/1:20)","progress":%v,"excerpt":"It was a dark night","note":%q,"color":"blue"}`,
		relPath, progress, note)
}

const bookmarkBody = `{"relPath":"shared/novel.epub","kind":"bookmark","startLocator":"epubcfi(/6/2!/4/2)","progress":0.1}`

// mark sends an upsert that has to succeed and decodes the mark it answers
// with.
func (h harness) mark(t *testing.T, id, body string) reading.Annotation {
	t.Helper()
	w := h.do(http.MethodPut, marksURL+id, body)
	var a reading.Annotation
	if err := json.Unmarshal(w.Body.Bytes(), &a); w.Code != http.StatusOK || err != nil {
		t.Fatalf("PUT %s = %d %s: %v", id, w.Code, w.Body.String(), err)
	}
	return a
}

// marks lists the caller's marks in a book by id.
func (h harness) marks(t *testing.T, relPath string) []reading.Annotation {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/reading/annotations?relPath="+relPath, "")
	var list []reading.Annotation
	if err := json.Unmarshal(w.Body.Bytes(), &list); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET marks in %s = %d %s: %v", relPath, w.Code, w.Body.String(), err)
	}
	return list
}

func ids(list []reading.Annotation) []string {
	out := []string{}
	for _, a := range list {
		out = append(out, a.ID)
	}
	return out
}

func TestAnnotations_RoundTrip(t *testing.T) {
	h := newHarness(t)
	if got := h.marks(t, "shared/novel.epub"); len(got) != 0 {
		t.Fatalf("marks with nothing stored = %v, want none", got)
	}

	highlight := h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, "Ominous"))
	if highlight.ID != highlightID || highlight.Kind != reading.KindHighlight || highlight.Note != "Ominous" ||
		highlight.Color != "blue" || highlight.Excerpt != "It was a dark night" || highlight.RelPath != "shared/novel.epub" {
		t.Errorf("PUT highlight = %+v", highlight)
	}
	for _, stamp := range []string{highlight.CreatedAt, highlight.UpdatedAt} {
		if _, err := time.Parse(time.RFC3339, stamp); err != nil {
			t.Errorf("time %q, want RFC 3339: %v", stamp, err)
		}
	}
	// A bookmark made later but earlier in the book lists first; without a
	// color it is yellow.
	bookmark := h.mark(t, bookmarkID, bookmarkBody)
	if bookmark.Color != "yellow" || bookmark.EndLocator != "" {
		t.Errorf("PUT bookmark = %+v, want yellow with no end", bookmark)
	}
	if got := ids(h.marks(t, "shared/novel.epub")); strings.Join(got, ",") != bookmarkID+","+highlightID {
		t.Errorf("marks = %v, want the bookmark then the highlight", got)
	}

	// Editing keeps the mark's id and creation time. The same UUID spelled in
	// upper case names the same mark.
	edited := h.mark(t, strings.ToUpper(highlightID), markBody("shared/novel.epub", 0.5, "Ominous, and cold"))
	if edited.ID != highlightID || edited.Note != "Ominous, and cold" || edited.CreatedAt != highlight.CreatedAt {
		t.Errorf("PUT edit = %+v, want the same mark with the new note", edited)
	}
	if got := h.marks(t, "shared/novel.epub"); len(got) != 2 || got[1] != edited {
		t.Errorf("marks after the edit = %+v, want the edited highlight second", got)
	}

	if w := h.do(http.MethodDelete, marksURL+bookmarkID, ""); w.Code != http.StatusNoContent {
		t.Fatalf("DELETE = %d %s, want 204", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodDelete, marksURL+bookmarkID, ""); w.Code != http.StatusNotFound {
		t.Errorf("DELETE again = %d %s, want 404", w.Code, w.Body.String())
	}
	if got := ids(h.marks(t, "shared/novel.epub")); strings.Join(got, ",") != highlightID {
		t.Errorf("marks after the delete = %v, want only the highlight", got)
	}
}

func TestAnnotations_ArePerUser(t *testing.T) {
	h := newHarness(t)
	founders := h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, "mine"))

	*h.principal = h.bob
	if got := h.marks(t, "shared/novel.epub"); len(got) != 0 {
		t.Errorf("another user lists %+v, want none", got)
	}
	// Bob can neither overwrite nor delete the founder's mark by its id.
	if w := h.do(http.MethodPut, marksURL+highlightID, markBody("shared/novel.epub", 0.2, "bob's")); w.Code != http.StatusConflict {
		t.Errorf("PUT another user's id = %d %s, want 409", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodDelete, marksURL+highlightID, ""); w.Code != http.StatusNotFound {
		t.Errorf("DELETE another user's id = %d %s, want 404", w.Code, w.Body.String())
	}
	bobs := h.mark(t, bookmarkID, bookmarkBody)

	*h.principal = h.founder
	if got := h.marks(t, "shared/novel.epub"); len(got) != 1 || got[0] != founders {
		t.Errorf("the founder's marks after bob's attempts = %+v, want only %+v", got, founders)
	}
	*h.principal = h.bob
	if got := h.marks(t, "shared/novel.epub"); len(got) != 1 || got[0] != bobs {
		t.Errorf("bob's marks = %+v, want only %+v", got, bobs)
	}
}

// One id names one mark in one book: reusing it on another book is refused
// rather than moving the mark.
func TestAnnotations_IDStaysWithItsBook(t *testing.T) {
	h := newHarness(t)
	h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, ""))
	if w := h.do(http.MethodPut, marksURL+highlightID, markBody("shared/manual.pdf", 0.5, "")); w.Code != http.StatusConflict {
		t.Errorf("PUT the id on another book = %d %s, want 409", w.Code, w.Body.String())
	}
	if got := h.marks(t, "shared/manual.pdf"); len(got) != 0 {
		t.Errorf("marks in the other book = %+v, want none", got)
	}
}

func TestAnnotations_NeedReadAccess(t *testing.T) {
	h := newHarness(t)
	refused := func(who, relPath string) {
		t.Helper()
		if w := h.do(http.MethodPut, marksURL+highlightID, markBody(relPath, 0.5, "")); w.Code != http.StatusNotFound {
			t.Errorf("PUT a mark on %s as %s = %d %s, want 404", relPath, who, w.Code, w.Body.String())
		}
		if w := h.do(http.MethodGet, "/api/v1/reading/annotations?relPath="+relPath, ""); w.Code != http.StatusNotFound {
			t.Errorf("GET marks on %s as %s = %d %s, want 404", relPath, who, w.Code, w.Body.String())
		}
	}
	refused("the founder", "shared/missing.epub")
	refused("the founder", "shared")
	*h.principal = h.bob
	refused("a user without access", "private/diary.epub")
	// A Books-only account reaches books, not other files (#4121).
	*h.principal = h.carol
	refused("a Books-only account", "shared/notes.txt")
	h.mark(t, bookmarkID, bookmarkBody)

	for _, p := range []string{"private/diary.epub", "shared/notes.txt"} {
		for _, who := range []accessutil.Principal{h.bob, h.carol} {
			n, err := h.database.Queries.CountBookAnnotations(context.Background(), db.CountBookAnnotationsParams{
				UserID: who.UserID, RelPath: p,
			})
			if err != nil || n != 0 {
				t.Errorf("refused writes left %d marks on %s: %v", n, p, err)
			}
		}
	}
}

func TestAnnotations_BadRequest(t *testing.T) {
	h := newHarness(t)
	long := strings.Repeat("x", reading.MaxLocatorBytes+1)
	base := map[string]any{
		"relPath": "shared/novel.epub", "kind": "highlight", "startLocator": "a", "endLocator": "b",
		"progress": 0.5, "excerpt": "", "note": "", "color": "green",
	}
	with := func(key string, value any) string {
		body := map[string]any{}
		for k, v := range base {
			body[k] = v
		}
		body[key] = value
		out, _ := json.Marshal(body)
		return string(out)
	}
	for name, req := range map[string][2]string{
		"id that is not a UUID":   {"not-a-uuid", with("note", "")},
		"bad body":                {highlightID, `{"relPath":`},
		"no relPath":              {highlightID, with("relPath", "")},
		"unknown kind":            {highlightID, with("kind", "note")},
		"no start":                {highlightID, with("startLocator", "")},
		"highlight with no end":   {highlightID, with("endLocator", "")},
		"start locator too long":  {highlightID, with("startLocator", long)},
		"end locator too long":    {highlightID, with("endLocator", long)},
		"progress above 1":        {highlightID, with("progress", 1.5)},
		"progress below 0":        {highlightID, with("progress", -0.5)},
		"excerpt too long":        {highlightID, with("excerpt", strings.Repeat("é", reading.MaxExcerptChars+1))},
		"note too long":           {highlightID, with("note", strings.Repeat("é", reading.MaxNoteChars+1))},
		"color not of the four":   {highlightID, with("color", "red")},
		"color in the wrong case": {highlightID, with("color", "Blue")},
	} {
		if w := h.do(http.MethodPut, marksURL+req[0], req[1]); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d %s, want 400", name, w.Code, w.Body.String())
		}
	}
	if got := h.marks(t, "shared/novel.epub"); len(got) != 0 {
		t.Errorf("refused writes stored %+v", got)
	}
	// Limits count characters, not bytes: exactly the limit in two-byte
	// characters is stored.
	excerpt, note := strings.Repeat("é", reading.MaxExcerptChars), strings.Repeat("é", reading.MaxNoteChars)
	base["excerpt"] = excerpt
	if got := h.mark(t, highlightID, with("note", note)); got.Excerpt != excerpt || got.Note != note {
		t.Error("an excerpt and a note of exactly the limit were not stored")
	}
}

func TestAnnotations_PerBookLimit(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, ""))
	// Raw SQL in a test: filling a book to the limit one generated statement
	// at a time would take ten thousand round trips.
	if _, err := h.database.Db.ExecContext(ctx, `
		INSERT INTO book_annotations (id, user_id, rel_path, kind, start_locator)
		SELECT gen_random_uuid()::text, $1, 'shared/novel.epub', 'bookmark', 'x'
		FROM generate_series(2, $2)`, h.founder.UserID, reading.MaxAnnotationsPerBook); err != nil {
		t.Fatal(err)
	}
	if w := h.do(http.MethodPut, marksURL+bookmarkID, bookmarkBody); w.Code != http.StatusConflict {
		t.Errorf("PUT a new mark on a full book = %d %s, want 409", w.Code, w.Body.String())
	}
	// A mark already stored can still be edited, another book still takes
	// marks, and so does another account on the same book.
	if got := h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, "edited")); got.Note != "edited" {
		t.Errorf("editing on a full book = %+v", got)
	}
	h.mark(t, bookmarkID, markBody("shared/manual.pdf", 0.5, ""))
	*h.principal = h.bob
	h.mark(t, "6f1c2a40-0d2b-4c55-9a51-0b7c1d6e2f03", bookmarkBody)
}

func TestAnnotations_FollowAMovedBook(t *testing.T) {
	h := newHarness(t)
	saved := h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, "keep me"))
	*h.principal = h.bob
	bobs := h.mark(t, bookmarkID, bookmarkBody)

	if err := files.MoveFile(files.MoveFileParams{
		Ctx: context.Background(), Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		OldFilePath: "shared", NewFilePath: "library",
	}); err != nil {
		t.Fatal(err)
	}
	testkit.GrantPathAccess(t, h.database, h.bob.UserID, "library", accessutil.Read)
	moved := func(a reading.Annotation) reading.Annotation {
		a.RelPath = "library/novel.epub"
		return a
	}
	if got := h.marks(t, "library/novel.epub"); len(got) != 1 || got[0] != moved(bobs) {
		t.Errorf("bob's marks after the move = %+v, want %+v", got, moved(bobs))
	}
	*h.principal = h.founder
	if got := h.marks(t, "library/novel.epub"); len(got) != 1 || got[0] != moved(saved) {
		t.Errorf("the founder's marks after the move = %+v, want %+v", got, moved(saved))
	}
}

func TestAnnotations_GoWithADeletedBook(t *testing.T) {
	h := newHarness(t)
	h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, ""))
	h.mark(t, bookmarkID, markBody("shared/manual.pdf", 0.5, ""))

	if err := files.DeleteFiles(files.DeleteFilesParams{
		Registry: h.store.Registry, EventBus: newBus(t), Database: h.database,
		FilePaths: []string{"shared/novel.epub"}, TrashedBy: h.founder.UserID,
	}); err != nil {
		t.Fatal(err)
	}
	// The cleanup runs after the delete returns.
	count := func(relPath string) int64 {
		n, err := h.database.Queries.CountBookAnnotations(context.Background(), db.CountBookAnnotationsParams{
			UserID: h.founder.UserID, RelPath: relPath,
		})
		if err != nil {
			t.Fatal(err)
		}
		return n
	}
	for deadline := time.Now().Add(5 * time.Second); count("shared/novel.epub") != 0 && time.Now().Before(deadline); {
		time.Sleep(10 * time.Millisecond)
	}
	if n := count("shared/novel.epub"); n != 0 {
		t.Errorf("the deleted book still has %d marks", n)
	}
	if n := count("shared/manual.pdf"); n != 1 {
		t.Errorf("the other book has %d marks, want 1", n)
	}
}

// markedBooks lists the caller's marked books.
func (h harness) markedBooks(t *testing.T) []reading.MarkedBook {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/reading/annotations/books", "")
	var list []reading.MarkedBook
	if err := json.Unmarshal(w.Body.Bytes(), &list); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET marked books = %d %s: %v", w.Code, w.Body.String(), err)
	}
	return list
}

func TestMarkedBooks_CountsEachBookNewestFirst(t *testing.T) {
	h := newHarness(t)
	if w := h.do(http.MethodGet, "/api/v1/reading/annotations/books", ""); w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != "[]" {
		t.Fatalf("marked books with nothing stored = %d %s, want an empty list", w.Code, w.Body.String())
	}

	h.mark(t, highlightID, markBody("shared/novel.epub", 0.5, "Ominous"))
	h.mark(t, "6f1c2a40-0d2b-4c55-9a51-0b7c1d6e2f03", markBody("shared/novel.epub", 0.7, ""))
	h.mark(t, bookmarkID, bookmarkBody)
	// Another account's marks are not counted.
	*h.principal = h.bob
	h.mark(t, "6f1c2a40-0d2b-4c55-9a51-0b7c1d6e2f05", markBody("shared/novel.epub", 0.1, "bob's"))
	*h.principal = h.founder
	// The manual is marked a minute later, so it lists first.
	later := time.Now().UTC().Add(time.Minute).Truncate(time.Second)
	h.markAt(t, "shared/manual.pdf", later)

	got := h.markedBooks(t)
	if len(got) != 2 {
		t.Fatalf("marked books = %+v, want the manual and the novel", got)
	}
	want := reading.MarkedBook{
		RelPath: "shared/manual.pdf", Name: "manual.pdf", Bookmarks: 1, LastMarkedAt: later.Format(time.RFC3339),
	}
	if got[0] != want {
		t.Errorf("first marked book = %+v, want %+v", got[0], want)
	}
	novel := got[1]
	if novel.RelPath != "shared/novel.epub" || novel.Bookmarks != 1 || novel.Highlights != 2 || novel.Notes != 1 {
		t.Errorf("the novel = %+v, want 1 bookmark, 2 highlights and 1 note", novel)
	}

	// Marking the novel again moves it to the front.
	h.markAt(t, "shared/novel.epub", later.Add(time.Minute))
	if got := h.markedBooks(t); len(got) != 2 || got[0].RelPath != "shared/novel.epub" || got[0].Bookmarks != 2 {
		t.Errorf("marked books after marking the novel again = %+v, want the novel first", got)
	}
}

// markAt stores a bookmark of the caller's in a book as of a time, past the
// handler's checks, so a test can order marks and mark files it cannot reach.
func (h harness) markAt(t *testing.T, relPath string, at time.Time) {
	t.Helper()
	if _, err := h.database.Queries.UpsertBookAnnotation(context.Background(), db.UpsertBookAnnotationParams{
		ID: uuid.NewString(), UserID: h.principal.UserID, RelPath: relPath,
		Kind: reading.KindBookmark, StartLocator: "x", Color: "yellow", Now: at,
	}); err != nil {
		t.Fatal(err)
	}
}

// A book the caller can no longer read, or that is gone, is left out, and
// its marks are kept for when it is back.
func TestMarkedBooks_LeaveOutBooksTheCallerCannotRead(t *testing.T) {
	h := newHarness(t)
	h.mark(t, highlightID, markBody("private/diary.epub", 0.5, ""))
	h.mark(t, bookmarkID, bookmarkBody)
	// Marks on a file that is not there, and on one a Books-only account does
	// not reach, each
	// later than the last so the order is known.
	at := time.Now().UTC().Add(time.Minute)
	for _, relPath := range []string{"shared/gone.epub", "shared/notes.txt"} {
		for _, who := range []accessutil.Principal{h.founder, h.bob, h.carol} {
			*h.principal = who
			h.markAt(t, relPath, at)
		}
		at = at.Add(time.Minute)
	}
	*h.principal = h.founder
	h.markAt(t, "private/diary.epub", at)
	paths := func() string {
		out := []string{}
		for _, b := range h.markedBooks(t) {
			out = append(out, b.RelPath)
		}
		return strings.Join(out, ",")
	}
	if got := paths(); got != "private/diary.epub,shared/notes.txt,shared/novel.epub" {
		t.Errorf("the founder's marked books = %q, want every file that is there", got)
	}
	// Bob reads shared but not private; Carol, with Books alone, reaches no
	// text file (#4121).
	*h.principal = h.bob
	if got := paths(); got != "shared/notes.txt" {
		t.Errorf("bob's marked books = %q, want only the note file he marked", got)
	}
	*h.principal = h.carol
	if got := paths(); got != "" {
		t.Errorf("a Books-only account's marked books = %q, want none", got)
	}
}

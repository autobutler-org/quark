package books

import (
	"encoding/json"
	"maps"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func (h *editHarness) rename(from, to string) AuthorRenameJSON {
	h.t.Helper()
	return h.renamePost("/authors/rename", renameAuthorRequest{From: from, To: to})
}

func (h *editHarness) renamePost(path string, body any) AuthorRenameJSON {
	h.t.Helper()
	var out AuthorRenameJSON
	if err := json.Unmarshal(h.do(http.MethodPost, path, body, http.StatusOK), &out); err != nil {
		h.t.Fatal(err)
	}
	return out
}

// shown is who every book is by and sorts under, and what is stored about it.
func (h *editHarness) shown() map[string]string {
	h.t.Helper()
	out := map[string]string{}
	for key, row := range rows(h.t, h.database) {
		out[key] = row.Authors + " " + row.AuthorSort + " " + row.Title
	}
	list, err := h.database.Db.Query("SELECT device_serial || ':' || rel_path, COALESCE(authors, 'none') FROM book_edits")
	if err != nil {
		h.t.Fatal(err)
	}
	defer func() { _ = list.Close() }()
	for list.Next() {
		var key, authors string
		if err := list.Scan(&key, &authors); err != nil {
			h.t.Fatal(err)
		}
		out[key] += " corrected " + authors
	}
	if err := list.Err(); err != nil {
		h.t.Fatal(err)
	}
	return out
}

// drain is the drives the library changed on, in the order they were told.
func (h *editHarness) drain() []string {
	h.t.Helper()
	var out []string
	for {
		select {
		case e := <-h.events:
			out = append(out, e.DeviceSerial)
		case <-time.After(200 * time.Millisecond):
			return out
		}
	}
}

// shelf is two spellings of one author on two drives: alone, first and last
// among co-authors, both at once, and already corrected.
func shelf(t *testing.T) *editHarness {
	t.Helper()
	h := newEditHarness(t)
	for serial, names := range map[string][]string{"": {"plain", "alone", "last", "both"}, "USB-1": {"first"}} {
		for _, name := range names {
			h.write(serial, "shared/"+name+".epub", epub3(t))
		}
	}
	h.rebuild()
	h.save("", "shared/alone.epub", Details{Title: "Alone", Authors: []string{"Le Guin, Ursula"}})
	h.save("", "shared/last.epub", Details{Title: "Last", Authors: []string{"Alan Lee", "LE GUIN, URSULA"}})
	h.save("", "shared/both.epub", Details{Title: "Both", Authors: []string{"Le Guin, Ursula", "Alan Lee", "Ursula K. Le Guin"}})
	h.save("USB-1", "shared/first.epub", Details{Title: "First", Authors: []string{"Le Guin, Ursula", "Alan Lee"}})
	h.drain()
	return h
}

func TestRenameAuthor_MergesAndUndoes(t *testing.T) {
	t.Parallel()
	h := shelf(t)
	was := h.shown()

	done := h.rename("le guin, ursula", "  Ursula K.  Le Guin ")
	if done.Changed != 4 || len(done.Before) != 4 || done.LeftAlone != 0 {
		t.Fatalf("rename = %+v", done)
	}
	if told := h.drain(); !slices.Equal(slices.Sorted(slices.Values(told)), []string{"", "USB-1"}) {
		t.Errorf("told %q, want each drive once", told)
	}
	want := map[string]string{
		":shared/plain.epub":      was[":shared/plain.epub"],
		":shared/alone.epub":      `["Ursula K. Le Guin"] Guin, Ursula K. Le Alone corrected ["Ursula K. Le Guin"]`,
		":shared/last.epub":       `["Alan Lee","Ursula K. Le Guin"] Lee, Alan Last corrected ["Alan Lee","Ursula K. Le Guin"]`,
		":shared/both.epub":       `["Ursula K. Le Guin","Alan Lee"] Guin, Ursula K. Le Both corrected ["Ursula K. Le Guin","Alan Lee"]`,
		"USB-1:shared/first.epub": `["Ursula K. Le Guin","Alan Lee"] Guin, Ursula K. Le First corrected ["Ursula K. Le Guin","Alan Lee"]`,
	}
	if got := h.shown(); !maps.Equal(got, want) {
		t.Errorf("after the merge = %v\nwant %v", got, want)
	}

	undone := h.renamePost("/authors/rename/undo", undoRenameRequest{Before: done.Before})
	if undone.Changed != 4 {
		t.Errorf("undo = %+v", undone)
	}
	if got := h.shown(); !maps.Equal(got, was) {
		t.Errorf("after undo = %v\nwant %v", got, was)
	}
}

// TestRenameAuthor_ABooksOwnAuthor renames an author no one had corrected:
// the rename lasts through a rebuild, the undo leaves no correction, and only
// capital letters can change.
func TestRenameAuthor_ABooksOwnAuthor(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	h.write("", "ring.epub", epub3(t))
	h.rebuild()
	was := h.shown()

	done := h.rename("J. R. R. Tolkien", "J. R. R. TOLKIEN")
	h.rebuild()
	if got := rows(t, h.database)[":ring.epub"].Authors; done.Changed != 1 || got != `["J. R. R. TOLKIEN"]` {
		t.Errorf("changed %d, authors after a rebuild = %s", done.Changed, got)
	}
	if again := h.rename("J. R. R. Tolkien", "J. R. R. TOLKIEN"); again.Changed != 0 {
		t.Errorf("the same rename again changed %d", again.Changed)
	}
	h.renamePost("/authors/rename/undo", undoRenameRequest{Before: done.Before})
	if n, got := h.corrections(), h.shown(); n != 0 || !maps.Equal(got, was) {
		t.Errorf("after undo: %d corrections, %v, want %v", n, got, was)
	}

	gone := done.Before[0]
	gone.RelPath = "gone.epub"
	if undone := h.renamePost("/authors/rename/undo", undoRenameRequest{Before: []BookAuthorsJSON{gone}}); undone.Changed != 0 || h.corrections() != 0 {
		t.Errorf("undo of a book that has gone = %+v", undone)
	}
}

func TestRenameAuthor_KeepsToWhatTheCallerCanWrite(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	for _, dir := range []string{"mine", "readable", "hidden"} {
		h.write("", dir+"/ring.epub", epub3(t))
	}
	h.rebuild()
	was := h.shown()
	all := h.rename("J. R. R. Tolkien", "Tolkien")
	h.renamePost("/authors/rename/undo", undoRenameRequest{Before: all.Before})
	h.drain()

	user := testkit.CreateUser(t, h.database, "bob")
	testkit.GrantPathAccess(t, h.database, user.ID, "mine", accessutil.Write)
	testkit.GrantPathAccess(t, h.database, user.ID, "readable", accessutil.Read)
	h.principal = accessutil.Principal{UserID: user.ID}

	done := h.rename("J. R. R. Tolkien", "Tolkien")
	if done.Changed != 1 || done.LeftAlone != 1 || done.Before[0].RelPath != "mine/ring.epub" {
		t.Errorf("rename = %+v", done)
	}
	if got := h.shown(); got[":readable/ring.epub"] != was[":readable/ring.epub"] || got[":hidden/ring.epub"] != was[":hidden/ring.epub"] {
		t.Errorf("books the caller cannot write to changed: %v", got)
	}

	// An undo naming every book reaches only the caller's own.
	forged := slices.Clone(all.Before)
	for i := range forged {
		forged[i].Authors = []string{"Mallory"}
	}
	undone := h.renamePost("/authors/rename/undo", undoRenameRequest{Before: forged})
	got := h.shown()
	if undone.Changed != 1 || undone.LeftAlone != 1 || got[":readable/ring.epub"] != was[":readable/ring.epub"] || got[":hidden/ring.epub"] != was[":hidden/ring.epub"] {
		t.Errorf("undo = %+v, books %v", undone, got)
	}
}

// TestRenameAuthor_AllOrNothing makes the last book of a rename fail.
func TestRenameAuthor_AllOrNothing(t *testing.T) {
	t.Parallel()
	h := shelf(t)
	was := h.shown()
	if _, err := h.database.Db.Exec("ALTER TABLE book_edits ADD CONSTRAINT no_last CHECK (rel_path <> 'shared/last.epub' OR authors NOT LIKE '%Ursula K.%')"); err != nil {
		t.Fatal(err)
	}
	h.do(http.MethodPost, "/authors/rename", renameAuthorRequest{From: "Le Guin, Ursula", To: "Ursula K. Le Guin"}, http.StatusInternalServerError)
	if got := h.shown(); !maps.Equal(got, was) {
		t.Errorf("after a failure = %v\nwant %v", got, was)
	}
	if told := h.drain(); len(told) != 0 {
		t.Errorf("told %q of a rename that failed", told)
	}
}

func TestRenameAuthor_Refusals(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	h.write("", "ring.epub", epub3(t))
	h.rebuild()
	for name, req := range map[string]renameAuthorRequest{
		"no new name": {From: "J. R. R. Tolkien", To: "  "},
		"no old name": {To: "Tolkien"},
		"a long name": {From: "J. R. R. Tolkien", To: strings.Repeat("a", maxFieldBytes+1)},
		"a control":   {From: "J. R. R. Tolkien", To: "a\x00b"},
	} {
		t.Log(name)
		h.do(http.MethodPost, "/authors/rename", req, http.StatusBadRequest)
	}
	for name, before := range map[string][]BookAuthorsJSON{
		"too many books":   make([]BookAuthorsJSON, MaxRenameBooks+1),
		"too many authors": {{Authors: make([]string, maxAuthors+1)}},
		"a long author":    {{Authors: []string{strings.Repeat("a", maxFieldBytes+1)}}},
	} {
		t.Log(name)
		h.do(http.MethodPost, "/authors/rename/undo", undoRenameRequest{Before: before}, http.StatusBadRequest)
	}

	// One book over the limit changes none.
	if _, err := h.database.Db.Exec(`
		INSERT INTO book_library (device_serial, rel_path, format, authors, size, mtime, scanner_version)
		SELECT '', 'many/' || n || '.epub', 'epub', '["Many"]', 0, 0, 0 FROM generate_series(0, $1::int) AS n`, MaxRenameBooks); err != nil {
		t.Fatal(err)
	}
	h.do(http.MethodPost, "/authors/rename", renameAuthorRequest{From: "Many", To: "Few"}, http.StatusBadRequest)
	if n := h.corrections(); n != 0 {
		t.Errorf("a rename over the limit corrected %d books", n)
	}
	if _, err := h.database.Db.Exec("DELETE FROM book_library WHERE rel_path = 'many/0.epub'"); err != nil {
		t.Fatal(err)
	}
	if done := h.rename("Many", "Few"); done.Changed != MaxRenameBooks {
		t.Errorf("a rename at the limit changed %d", done.Changed)
	}
}

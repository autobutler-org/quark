package books

// cspell:ignore ALBUMARTIST Tolkien Beren Lúthien lúthien

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type editUSB struct {
	storageutil.UsbDevice
}

func (editUSB) GetSerial() string { return "USB-1" }

// editHarness is the books router over an internal drive and a USB drive.
type editHarness struct {
	t         *testing.T
	database  *db.DatabaseSqlc
	registry  vfs.Registry
	dirs      map[string]string
	principal accessutil.Principal
	events    <-chan eventbus.Event
	do        func(method, path string, body any, want int) []byte
}

func newEditHarness(t *testing.T) *editHarness {
	t.Helper()
	usb := t.TempDir()
	store := testkit.NewTempStorage(t, storageutil.Device{Name: "USB", MountPoint: usb, UsbInfo: editUSB{}})
	bus, events := testkit.NewEventBus(t)
	h := &editHarness{
		t: t, database: dbtest.NewDB(t), registry: store.Registry, principal: accessutil.System, events: events,
		dirs: map[string]string{
			"":      store.FilesPath,
			"USB-1": filepath.Join(usb, "quark", "data", "files"),
		},
	}
	for _, dir := range h.dirs {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return h.principal }),
		testkit.WithRouter(NewRouter(Deps{Database: h.database, EventBus: bus, Storage: store.Service, VFSRegistry: store.Registry})),
	)
	h.do = func(method, path string, body any, want int) []byte {
		t.Helper()
		w := testkit.DoJSON(engine, method, "/api/v1/books"+path, body)
		if w.Code != want {
			t.Fatalf("%s %s = %d %s, want %d", method, path, w.Code, w.Body.String(), want)
		}
		return w.Body.Bytes()
	}
	return h
}

func (h *editHarness) fs(serial string) vfs.VFS {
	h.t.Helper()
	fsys, err := vfs.FilesFS(h.registry, serial)
	if err != nil {
		h.t.Fatal(err)
	}
	return fsys
}

func (h *editHarness) write(serial, rel string, data []byte) {
	h.t.Helper()
	full := filepath.Join(h.dirs[serial], filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		h.t.Fatal(err)
	}
	if err := os.WriteFile(full, data, 0o644); err != nil {
		h.t.Fatal(err)
	}
}

// rebuild drops every library row and reads both drives again.
func (h *editHarness) rebuild() {
	h.t.Helper()
	for serial := range h.dirs {
		if _, err := DropDevice(context.Background(), h.database.Db, serial); err != nil {
			h.t.Fatal(err)
		}
		if _, err := BackfillDevice(context.Background(), h.database.Db, h.fs(serial), serial); err != nil {
			h.t.Fatal(err)
		}
	}
}

func (h *editHarness) save(serial, rel string, d Details) BookEditJSON {
	h.t.Helper()
	var out BookEditJSON
	body := h.do(http.MethodPut, "/edits", bookEditRequest{
		BookRefJSON: BookRefJSON{RelPath: rel, DeviceSerial: serial}, EditableDetailsJSON: detailsJSON(d),
	}, http.StatusOK)
	if err := json.Unmarshal(body, &out); err != nil {
		h.t.Fatal(err)
	}
	return out
}

func (h *editHarness) title(serial, rel string) string {
	h.t.Helper()
	return rows(h.t, h.database)[serial+":"+rel].Title
}

func (h *editHarness) corrections() int {
	h.t.Helper()
	var n int
	if err := h.database.Db.QueryRow("SELECT COUNT(*) FROM book_edits").Scan(&n); err != nil {
		h.t.Fatal(err)
	}
	return n
}

func editQuery(serial, rel string) string {
	return "/edits?" + url.Values{"path": {rel}, "serial": {serial}}.Encode()
}

var fellowship = Details{
	Title: "The Fellowship of the Ring", Authors: []string{"J. R. R. Tolkien"},
	Series: "The Lord of the Rings", SeriesIndex: 1,
}

func TestBookEdits_CorrectsEveryViewAndNotTheFile(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	data := epub3(t)
	h.write("", "ring.epub", data)
	h.rebuild()

	saved := h.save("", "ring.epub", Details{
		Title: "  A  New Title ", Authors: []string{"Beren Lúthien", "", "beren lúthien", "Alan Lee"}, Series: "Middle-earth", SeriesIndex: 2.5,
	})
	want := EditableDetailsJSON{Title: "A New Title", Authors: []string{"Beren Lúthien", "Alan Lee"}, Series: "Middle-earth", SeriesIndex: 2.5}
	same := func(a, b EditableDetailsJSON) bool {
		return a.Title == b.Title && slices.Equal(a.Authors, b.Authors) && a.Series == b.Series && a.SeriesIndex == b.SeriesIndex
	}
	if !same(saved.EditableDetailsJSON, want) || !same(saved.Own, detailsJSON(fellowship)) {
		t.Errorf("saved = %+v", saved)
	}
	row := rows(t, h.database)[":ring.epub"]
	if row.Title != "A New Title" || row.SortTitle != "New Title, A" || row.AuthorSort != "Lúthien, Beren" ||
		row.Authors != `["Beren Lúthien","Alan Lee"]` || row.Series != "Middle-earth" || row.SeriesIndex != 2.5 {
		t.Errorf("row = %+v", row)
	}
	select {
	case e := <-h.events:
		if e.Kind != eventbus.EventBookLibraryChanged || e.DeviceSerial != "" {
			t.Errorf("event = %+v", e)
		}
	case <-time.After(5 * time.Second):
		t.Error("no book_library_changed")
	}

	var list []BookJSON
	if err := json.Unmarshal(h.do(http.MethodGet, "?q=middle", nil, http.StatusOK), &list); err != nil || len(list) != 1 || list[0].Title != "A New Title" {
		t.Errorf("search by the corrected series = %+v, %v", list, err)
	}
	var manifest ManifestJSON
	if err := json.Unmarshal(h.do(http.MethodGet, "/manifest?path=ring.epub", nil, http.StatusOK), &manifest); err != nil {
		t.Fatal(err)
	}
	if m := manifest.Metadata; m.Title != "A New Title" || m.TitleSort != "" || len(m.Authors) != 2 || m.Authors[0].Name != "Beren Lúthien" || m.Series != "Middle-earth" {
		t.Errorf("manifest = %+v", m)
	}
	var got BookEditJSON
	if err := json.Unmarshal(h.do(http.MethodGet, editQuery("", "ring.epub"), nil, http.StatusOK), &got); err != nil || !same(got.EditableDetailsJSON, want) || !same(got.Own, detailsJSON(fellowship)) {
		t.Errorf("GET = %+v, %v", got, err)
	}
	if after, err := os.ReadFile(filepath.Join(h.dirs[""], "ring.epub")); err != nil || !bytes.Equal(after, data) {
		t.Errorf("the file changed: %v", err)
	}

	// Taken out of its series, and the title back to the book's own.
	h.save("", "ring.epub", Details{Title: fellowship.Title, Authors: fellowship.Authors, SeriesIndex: 4})
	row = rows(t, h.database)[":ring.epub"]
	if row.Title != fellowship.Title || row.SortTitle != "Fellowship of the Ring, The" || row.AuthorSort != "Tolkien, J. R. R." || row.Series != "" || row.SeriesIndex != 0 {
		t.Errorf("row out of its series = %+v", row)
	}
	edit, err := h.database.Queries.GetBookEdit(context.Background(), db.GetBookEditParams{RelPath: "ring.epub"})
	if err != nil || edit.Title.Valid || edit.Authors.Valid || !edit.Series.Valid {
		t.Errorf("only the series is corrected, stored %+v, %v", edit, err)
	}

	// Every field back to the book's own leaves no row, and so does dropping.
	h.save("", "ring.epub", fellowship)
	if n := h.corrections(); n != 0 {
		t.Errorf("corrections with nothing corrected = %d", n)
	}
	h.save("", "ring.epub", Details{Title: "Other"})
	h.do(http.MethodDelete, editQuery("", "ring.epub"), nil, http.StatusOK)
	if n, title := h.corrections(), h.title("", "ring.epub"); n != 0 || title != fellowship.Title {
		t.Errorf("after dropping: %d corrections, title %q", n, title)
	}
}

func TestBookEdits_Refusals(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	h.write("", "shared/ring.epub", epub3(t))
	h.write("", "notes.txt", []byte("not a book"))
	backedUp := "users/bob/" + storageutil.ComputerBackupDir + "/laptop/ring.epub"
	h.write("", backedUp, epub3(t))
	h.rebuild()
	put := func(rel string, d Details) bookEditRequest {
		return bookEditRequest{BookRefJSON: BookRefJSON{RelPath: rel}, EditableDetailsJSON: detailsJSON(d)}
	}
	for name, d := range map[string]Details{
		"no title":      {Title: "  "},
		"a long title":  {Title: strings.Repeat("a", maxFieldBytes+1)},
		"a control":     {Title: "a\x00b"},
		"a long author": {Title: "a", Authors: []string{strings.Repeat("a", maxFieldBytes+1)}},
	} {
		t.Log(name)
		h.do(http.MethodPut, "/edits", put("shared/ring.epub", d), http.StatusBadRequest)
	}
	h.do(http.MethodPut, "/edits", put("", fellowship), http.StatusBadRequest)
	h.do(http.MethodPut, "/edits", put("missing.epub", fellowship), http.StatusNotFound)
	h.do(http.MethodPut, "/edits", put("notes.txt", fellowship), http.StatusNotFound)
	h.do(http.MethodPut, "/edits", put("shared", fellowship), http.StatusNotFound)
	// Saving a correction writes a library row, so a backed-up book takes none.
	h.do(http.MethodPut, "/edits", put(backedUp, fellowship), http.StatusNotFound)
	h.do(http.MethodGet, editQuery("GONE", "shared/ring.epub"), nil, http.StatusNotFound)

	canEdit := func() bool {
		var d BookDetailsJSON
		if err := json.Unmarshal(h.do(http.MethodGet, "/details?path=shared/ring.epub", nil, http.StatusOK), &d); err != nil {
			t.Fatal(err)
		}
		return d.CanEdit
	}
	user := testkit.CreateUser(t, h.database, "bob")
	h.principal = accessutil.Principal{UserID: user.ID}
	every := func(want int) {
		h.do(http.MethodGet, editQuery("", "shared/ring.epub"), nil, want)
		h.do(http.MethodPut, "/edits", put("shared/ring.epub", Details{Title: "Bob's"}), want)
		h.do(http.MethodDelete, editQuery("", "shared/ring.epub"), nil, want)
	}
	every(http.StatusNotFound)
	testkit.GrantPathAccess(t, h.database, user.ID, "shared", accessutil.Read)
	every(http.StatusForbidden)
	if canEdit() {
		t.Error("a reader is told they can edit")
	}
	testkit.GrantPathAccess(t, h.database, user.ID, "shared", accessutil.Write)
	if !canEdit() {
		t.Error("a writer is told they cannot edit")
	}
	every(http.StatusOK)
}

// TestBookEdits_SurviveARebuildAndAMove: a correction lasts through a dropped
// library, a rename, a folder move and a move to another drive, for a book
// that is a folder too, and replaces one stored at the destination.
func TestBookEdits_SurviveARebuildAndAMove(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	ctx := context.Background()
	h.write("", "a/ring.epub", epub3(t))
	h.write("", "a/metadata.opf", []byte(epub3OPF))
	h.write("", "Audiobooks/Dune/1.flac", minimalFLAC(nil, "TITLE=One", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert"))
	h.write("", "Audiobooks/Dune/2.flac", minimalFLAC(nil, "TITLE=Two", "ALBUM=Dune", "ALBUMARTIST=Frank Herbert"))
	h.rebuild()
	h.save("", "a/ring.epub", Details{Title: "Ring"})
	h.save("", "Audiobooks/Dune", Details{Title: "Dune, read aloud", Authors: []string{"Frank Herbert"}})
	h.rebuild()

	move := func(oldSerial, oldPath, newSerial, newPath string) {
		t.Helper()
		to := filepath.Join(h.dirs[newSerial], filepath.FromSlash(newPath))
		if err := os.MkdirAll(filepath.Dir(to), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(filepath.Join(h.dirs[oldSerial], filepath.FromSlash(oldPath)), to); err != nil {
			t.Fatal(err)
		}
		if err := reading.MovePath(ctx, h.database.Queries, oldSerial, oldPath, newSerial, newPath); err != nil {
			t.Fatal(err)
		}
		h.rebuild()
	}
	check := func(serial, rel, want string) {
		t.Helper()
		if got := h.title(serial, rel); got != want {
			t.Errorf("title of %s:%s = %q, want %q", serial, rel, got, want)
		}
	}
	check("", "a/ring.epub", "Ring")
	check("", "Audiobooks/Dune", "Dune, read aloud")
	move("", "a/ring.epub", "", "a/one.epub")
	check("", "a/one.epub", "Ring")
	move("", "a", "", "b/c")
	check("", "b/c/one.epub", "Ring")
	move("", "Audiobooks/Dune", "USB-1", "Audiobooks/Herbert")
	check("USB-1", "Audiobooks/Herbert", "Dune, read aloud")

	h.write("USB-1", "d/one.epub", epub3(t))
	h.save("USB-1", "d/one.epub", Details{Title: "Replaced"})
	move("", "b/c/one.epub", "USB-1", "d/one.epub")
	check("USB-1", "d/one.epub", "Ring")
	h.write("", "plain.epub", epub3(t))
	move("", "plain.epub", "USB-1", "d/one.epub")
	check("USB-1", "d/one.epub", fellowship.Title)
	if n := h.corrections(); n != 1 {
		t.Errorf("corrections left = %d, want the audiobook's", n)
	}
}

// TestBookEdits_SurviveTheTrash: a trashed book keeps its correction while it
// waits, a restore brings it back before anything reads the book, and
// deleting the book for good drops it.
func TestBookEdits_SurviveTheTrash(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	h.write("", "shelf/ring.epub", epub3(t))
	h.write("", "shelf/deep/ring.epub", epub3(t))
	h.write("", "ring.epub", epub3(t))
	h.rebuild()
	for _, rel := range []string{"shelf/ring.epub", "shelf/deep/ring.epub", "ring.epub"} {
		h.save("", rel, Details{Title: "Corrected " + rel})
	}
	device := trash.Device{Registry: h.registry}
	remove := func(rel string) string {
		t.Helper()
		trashed, err := trash.Trash(trash.TrashParams{Device: device, Paths: []string{rel}})
		var cleanup sync.WaitGroup
		if err := trash.FinishDelete(trash.FinishDeleteParams{
			Background: &cleanup, Database: h.database, EventBus: eventbus.New(), FilePaths: []string{rel}, Trashed: trashed, TrashErr: err,
		}); err != nil {
			t.Fatal(err)
		}
		cleanup.Wait()
		return trashed.Trashed[0].TrashName
	}
	restore := func(ref vfs.TrashRef) {
		t.Helper()
		if _, err := trash.Restore(trash.RestoreParams{Device: device, Database: h.database, Items: []vfs.TrashRef{ref}}); err != nil {
			t.Fatal(err)
		}
		h.rebuild()
	}
	check := func(rel string) {
		t.Helper()
		if got := h.title("", rel); got != "Corrected "+rel {
			t.Errorf("title of %s after the restore = %q", rel, got)
		}
	}

	name := remove("ring.epub")
	// Another book at the same path starts from its own details, and goes
	// again before the first comes back.
	h.write("", "ring.epub", epub3(t))
	h.rebuild()
	if got := h.title("", "ring.epub"); got != fellowship.Title {
		t.Errorf("a new book took the trashed one's title: %q", got)
	}
	if err := os.Remove(filepath.Join(h.dirs[""], "ring.epub")); err != nil {
		t.Fatal(err)
	}
	restore(vfs.TrashRef{TrashName: name})
	check("ring.epub")

	name = remove("shelf")
	restore(vfs.TrashRef{TrashName: name, Path: "deep/ring.epub"})
	check("shelf/deep/ring.epub")
	if n := h.corrections(); n != 3 {
		t.Errorf("corrections with one book still in the trash = %d, want 3", n)
	}
	deleted, err := trash.Delete(trash.DeleteParams{Device: device, Items: []vfs.TrashRef{{TrashName: name}}})
	if err != nil {
		t.Fatal(err)
	}
	trash.DropBookEdits(context.Background(), h.database, "", deleted.Removed)
	if n := h.corrections(); n != 2 {
		t.Errorf("corrections after deleting for good = %d, want 2", n)
	}
}

// TestBookEdits_AScanCannotUndoASave saves while the same book is being
// scanned, when it has a row and when it does not.
func TestBookEdits_AScanCannotUndoASave(t *testing.T) {
	t.Parallel()
	h := newEditHarness(t)
	h.write("", "ring.epub", epub3(t))
	ctx := context.Background()
	fi, err := h.fs("").Stat(ctx, "ring.epub")
	if err != nil {
		t.Fatal(err)
	}
	for i := range 40 {
		if _, err := h.database.Db.Exec("DELETE FROM book_edits"); err != nil {
			t.Fatal(err)
		}
		if i%2 == 0 {
			if _, err := h.database.Db.Exec("DELETE FROM book_library"); err != nil {
				t.Fatal(err)
			}
		}
		var wg sync.WaitGroup
		for range 3 {
			wg.Go(func() {
				if err := indexFile(ctx, h.database.Db, h.fs(""), "", "ring.epub", fi); err != nil {
					t.Error(err)
				}
			})
		}
		wg.Go(func() {
			if _, err := SaveEdit(ctx, SaveEditParams{
				EditParams: EditParams{DB: h.database.Db, FS: h.fs(""), RelPath: "ring.epub"}, Details: Details{Title: "Saved"},
			}); err != nil {
				t.Error(err)
			}
		})
		wg.Wait()
		if got := h.title("", "ring.epub"); got != "Saved" {
			t.Fatalf("round %d: title = %q", i, got)
		}
	}
}

package trash_test

import (
	"bytes"
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type trashItem struct {
	TrashName    string    `json:"trashName"`
	Name         string    `json:"name"`
	OriginalPath string    `json:"originalPath"`
	IsDir        bool      `json:"isDir"`
	Size         int64     `json:"size"`
	TrashedAt    time.Time `json:"trashedAt"`
	ExpiresAt    time.Time `json:"expiresAt"`
}

type listResponse struct {
	RetentionDays int         `json:"retentionDays"`
	Items         []trashItem `json:"items"`
}

type harness struct {
	engine          *gin.Engine
	filesDir        string
	files           *vfs.StorageServiceVFS
	events          <-chan eventbus.Event
	database        *db.DatabaseSqlc
	bg              *sync.WaitGroup
	principal       *accessutil.Principal
	privateUnlocked *bool
}

// newHarness mounts the trash and files routers over an internal device in a
// temp directory and a migrated database.
func newHarness(t *testing.T) harness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	bus, events := testkit.NewEventBus(t)
	database := dbtest.NewDB(t)
	bg := &sync.WaitGroup{}
	t.Cleanup(bg.Wait)

	system := accessutil.System
	principal := &system
	privateUnlocked := new(bool)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "privateUnlocked", *privateUnlocked)
			c.Next()
		}),
		testkit.WithRouter(
			trash.NewRouter(trash.Deps{
				Database:    database,
				EventBus:    bus,
				Storage:     store.Service,
				VFSRegistry: store.Registry,
			}),
			files.NewRouter(files.Deps{
				Background:  bg,
				Database:    database,
				EventBus:    bus,
				Storage:     store.Service,
				VFSRegistry: store.Registry,
			}),
		),
	)
	return harness{
		engine: engine, filesDir: store.FilesPath, files: store.Files,
		events: events, database: database, bg: bg, principal: principal,
		privateUnlocked: privateUnlocked,
	}
}

func (h harness) reset(t *testing.T) {
	t.Helper()
	h.bg.Wait()
	// Drain any leftover bus events so the next test case starts cleanly.
	for {
		select {
		case <-h.events:
		default:
			goto drained
		}
	}
drained:
	if _, err := h.database.Db.Exec(`DELETE FROM path_access; DELETE FROM photo_visibility;`); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(h.filesDir); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(storageutil.TrashRoot(h.filesDir)); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(h.filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	h.as(accessutil.System)
	*h.privateUnlocked = false
}

func (h harness) rows(t *testing.T) []string {
	t.Helper()
	result, err := h.database.Db.Query(`SELECT rel_path FROM path_access ORDER BY rel_path`)
	if err != nil {
		t.Fatal(err)
	}
	defer result.Close()
	paths := []string{}
	for result.Next() {
		var p string
		if err := result.Scan(&p); err != nil {
			t.Fatal(err)
		}
		paths = append(paths, p)
	}
	slices.Sort(paths)
	return paths
}

func (h harness) trashNameOf(t *testing.T, originalPath string) string {
	t.Helper()
	for _, item := range h.list(t).Items {
		if item.OriginalPath == originalPath {
			return item.TrashName
		}
	}
	t.Fatalf("nothing in the trash came from %s", originalPath)
	return ""
}

func (h harness) as(principal accessutil.Principal) {
	*h.principal = principal
}

func (h harness) user(t *testing.T, name string, grants map[string]accessutil.Level) accessutil.Principal {
	t.Helper()
	created := testkit.CreateUser(t, h.database, name)
	for rel, level := range grants {
		testkit.GrantPathAccess(t, h.database, created.ID, rel, level)
	}
	return accessutil.Principal{UserID: created.ID}
}

func (h harness) originals(t *testing.T) []string {
	t.Helper()
	paths := []string{}
	for _, item := range h.list(t).Items {
		paths = append(paths, item.OriginalPath)
	}
	slices.Sort(paths)
	return paths
}

func expectTrashCodes(t *testing.T, want int, responses map[string]*httptest.ResponseRecorder) {
	t.Helper()
	for name, w := range responses {
		if w.Code != want {
			t.Errorf("%s = %d, want %d: %s", name, w.Code, want, w.Body.String())
		}
	}
}

func (h harness) do(method, path string, body any) *httptest.ResponseRecorder {
	if body == nil {
		return testkit.DoRequest(h.engine, method, path, nil, "")
	}
	return testkit.DoJSON(h.engine, method, path, body)
}

func (h harness) write(t *testing.T, rel, content string) {
	t.Helper()
	testkit.WriteFile(t, h.filesDir, rel, []byte(content))
}

func (h harness) deleteFile(t *testing.T, rootDir, name string) {
	t.Helper()
	w := h.do(http.MethodDelete, "/api/v1/files?rootDir="+rootDir+"&filePaths="+name, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	h.waitFor(t, event(eventbus.EventTrashChanged, ""), event(eventbus.EventDelete, filepath.ToSlash(filepath.Join(rootDir, name))))
}

func (h harness) list(t *testing.T) listResponse {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/trash", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list trash returned %d: %s", w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[listResponse](t, w)
}

func (h harness) waitFor(t *testing.T, want ...eventbus.Event) {
	t.Helper()
	pending := map[eventbus.Event]bool{}
	for _, w := range want {
		pending[w] = true
	}
	timeout := time.After(2 * time.Second)
	for len(pending) > 0 {
		select {
		case evt := <-h.events:
			delete(pending, eventbus.Event{Kind: evt.Kind, Path: evt.Path})
		case <-timeout:
			t.Fatalf("missing events: %v", pending)
		}
	}
}

func refs(names ...string) []map[string]string {
	out := make([]map[string]string, len(names))
	for i, name := range names {
		out[i] = map[string]string{"trashName": name}
	}
	return out
}

func event(kind eventbus.EventKind, path string) eventbus.Event {
	return eventbus.Event{Kind: kind, Path: path}
}

type contentsResponse struct {
	Items []struct {
		Name       string    `json:"name"`
		Path       string    `json:"path"`
		IsDir      bool      `json:"isDir"`
		Size       int64     `json:"size"`
		ModifiedAt time.Time `json:"modifiedAt"`
	} `json:"items"`
	OriginalPath string    `json:"originalPath"`
	ExpiresAt    time.Time `json:"expiresAt"`
}

func (h harness) trashAlbum(t *testing.T) string {
	t.Helper()
	h.write(t, "pics/album/cover.jpg", "cover")
	h.write(t, "pics/album/2024/one.jpg", "1")
	h.deleteFile(t, "pics", "album")
	return h.list(t).Items[0].TrashName
}

func (h harness) contents(t *testing.T, trashName, path string) contentsResponse {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/trash/contents?trashName="+url.QueryEscape(trashName)+"&path="+url.QueryEscape(path), nil)
	if w.Code != http.StatusOK {
		t.Fatalf("contents returned %d: %s", w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[contentsResponse](t, w)
}

// TestTrash_AccessAndOwnership verifies path_access tracking, admin no-row
// behavior, per-user isolation, and shared-folder permissions (#1905).
func TestTrash_AccessAndOwnership(t *testing.T) {
	h := newHarness(t)

	t.Run("access rows follow the trash", func(t *testing.T) {
		h.reset(t)
		user := testkit.CreateUser(t, h.database, "access-bob")
		for _, rel := range []string{"docs/notes.txt", "album", "album/one.jpg"} {
			testkit.GrantPathAccess(t, h.database, user.ID, rel, accessutil.Owner)
		}
		h.write(t, "docs/notes.txt", "hello")
		h.write(t, "album/one.jpg", "1")

		h.deleteFile(t, "docs", "notes.txt")
		h.deleteFile(t, "", "album")
		notes, album := h.trashNameOf(t, "docs/notes.txt"), h.trashNameOf(t, "album")
		expectRows := func(step string, want ...string) {
			t.Helper()
			slices.Sort(want)
			if got := h.rows(t); !slices.Equal(got, want) {
				t.Fatalf("after %s: rows = %v, want %v", step, got, want)
			}
		}
		expectRows("trashing", ".trash/"+notes, ".trash/"+album, ".trash/"+album+"/one.jpg")

		if w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(notes)}); w.Code != http.StatusOK {
			t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
		}
		expectRows("restoring", "docs/notes.txt", ".trash/"+album, ".trash/"+album+"/one.jpg")

		h.deleteFile(t, "docs", "notes.txt")
		notes = h.trashNameOf(t, "docs/notes.txt")
		if w := h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(notes)}); w.Code != http.StatusOK {
			t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
		}
		expectRows("deleting for good", ".trash/"+album, ".trash/"+album+"/one.jpg")

		h.write(t, "docs/notes.txt", "again")
		if w := h.do(http.MethodPost, "/api/v1/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK {
			t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
		}
		expectRows("emptying")
	})

	t.Run("writes no access rows for an admin", func(t *testing.T) {
		h.reset(t)
		h.write(t, "a.txt", "a")
		h.write(t, "dir/b.txt", "b")
		h.deleteFile(t, "", "a.txt")
		h.deleteFile(t, "", "dir")

		if w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(h.trashNameOf(t, "a.txt"))}); w.Code != http.StatusOK {
			t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
		}
		if w := h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(h.trashNameOf(t, "dir"))}); w.Code != http.StatusOK {
			t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
		}
		h.deleteFile(t, "", "a.txt")
		if w := h.do(http.MethodPost, "/api/v1/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK {
			t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
		}
		if got := h.rows(t); len(got) != 0 {
			t.Errorf("path_access rows after admin trash operations = %v, want none", got)
		}
	})

	t.Run("is per user", func(t *testing.T) {
		h.reset(t)
		admin := *h.principal
		bob := h.user(t, "peruser-bob", map[string]accessutil.Level{"bob": accessutil.Write})
		eve := h.user(t, "peruser-eve", map[string]accessutil.Level{"eve": accessutil.Write})
		h.write(t, "bob/a.txt", "a")
		h.write(t, "bob/dir/c.txt", "c")
		h.write(t, "eve/b.txt", "b")

		h.as(bob)
		h.deleteFile(t, "bob", "a.txt")
		h.deleteFile(t, "bob", "dir")
		h.as(eve)
		h.deleteFile(t, "eve", "b.txt")
		h.as(admin)
		bobFile, bobDir := h.trashNameOf(t, "bob/a.txt"), h.trashNameOf(t, "bob/dir")

		for _, tc := range []struct {
			who       string
			principal accessutil.Principal
			want      []string
		}{
			{"bob", bob, []string{"bob/a.txt", "bob/dir"}},
			{"eve", eve, []string{"eve/b.txt"}},
			{"the admin", admin, []string{"bob/a.txt", "bob/dir", "eve/b.txt"}},
		} {
			h.as(tc.principal)
			if got := h.originals(t); !slices.Equal(got, tc.want) {
				t.Errorf("%s sees %v, want %v", tc.who, got, tc.want)
			}
		}

		h.as(eve)
		expectTrashCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
			"eve restoring bob's file": h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(bobFile)}),
			"eve deleting bob's file":  h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(bobFile)}),
			"eve opening bob's folder": h.do(http.MethodGet, "/api/v1/trash/contents?trashName="+url.QueryEscape(bobDir), nil),
		})
		w := h.do(http.MethodPost, "/api/v1/trash/empty", map[string]any{"serial": ""})
		if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":1`)) {
			t.Fatalf("eve's empty returned %d: %s", w.Code, w.Body.String())
		}

		h.as(admin)
		if got, want := h.originals(t), []string{"bob/a.txt", "bob/dir"}; !slices.Equal(got, want) {
			t.Errorf("after eve emptied her trash it holds %v, want %v", got, want)
		}

		h.as(bob)
		expectTrashCodes(t, http.StatusOK, map[string]*httptest.ResponseRecorder{
			"bob opening his folder": h.do(http.MethodGet, "/api/v1/trash/contents?trashName="+url.QueryEscape(bobDir), nil),
			"bob restoring his file": h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(bobFile)}),
		})
	})

	t.Run("in a shared folder", func(t *testing.T) {
		h.reset(t)
		admin := *h.principal
		bob := h.user(t, "shared-bob", map[string]accessutil.Level{"shared": accessutil.Write})
		carol := h.user(t, "shared-carol", map[string]accessutil.Level{"shared": accessutil.Read})
		dave := h.user(t, "shared-dave", map[string]accessutil.Level{"shared": accessutil.Write})
		h.write(t, "shared/c.txt", "c")
		h.write(t, "shared/d.txt", "d")
		h.write(t, "shared/legacy.txt", "old")

		h.as(bob)
		h.deleteFile(t, "shared", "c.txt")
		h.deleteFile(t, "shared", "d.txt")
		if _, err := h.files.Trash(context.Background(), []string{"legacy.txt"}, vfs.TrashOptions{RootDir: "shared"}); err != nil {
			t.Fatal(err)
		}
		h.as(admin)
		c, d, legacy := h.trashNameOf(t, "shared/c.txt"), h.trashNameOf(t, "shared/d.txt"), h.trashNameOf(t, "shared/legacy.txt")

		h.as(carol)
		if got, want := h.originals(t), []string{"shared/c.txt", "shared/d.txt"}; !slices.Equal(got, want) {
			t.Errorf("the reader sees %v, want %v", got, want)
		}
		expectTrashCodes(t, http.StatusForbidden, map[string]*httptest.ResponseRecorder{
			"the reader restoring": h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(c)}),
			"the reader deleting":  h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(c)}),
		})
		expectTrashCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
			"the reader restoring the legacy item": h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(legacy)}),
		})
		if w := h.do(http.MethodPost, "/api/v1/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK ||
			!bytes.Contains(w.Body.Bytes(), []byte(`"deleted":0`)) {
			t.Errorf("the reader's empty returned %d: %s", w.Code, w.Body.String())
		}

		h.as(dave)
		expectTrashCodes(t, http.StatusOK, map[string]*httptest.ResponseRecorder{
			"a writer restoring someone else's item": h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(c)}),
			"a writer deleting someone else's item":  h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(d)}),
		})

		h.as(bob)
		if got := h.originals(t); len(got) != 0 {
			t.Errorf("bob still sees %v; the legacy item is not his to see", got)
		}
		h.as(admin)
		if got, want := h.originals(t), []string{"shared/legacy.txt"}; !slices.Equal(got, want) {
			t.Errorf("the admin sees %v, want %v", got, want)
		}
	})
}

// TestTrash_ValidationAndEmpty covers empty listings and invalid request
// parameters across list, restore, delete, and contents routes on one DB.
func TestTrash_ValidationAndEmpty(t *testing.T) {
	h := newHarness(t)

	t.Run("empty list is an array", func(t *testing.T) {
		w := h.do(http.MethodGet, "/api/v1/trash", nil)
		if w.Code != http.StatusOK {
			t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
		}
		if !bytes.Contains(w.Body.Bytes(), []byte(`"items":[]`)) {
			t.Errorf("empty trash should list items as []: %s", w.Body.String())
		}
	})

	t.Run("unknown serial is 404", func(t *testing.T) {
		if w := h.do(http.MethodGet, "/api/v1/trash?serial=NOPE", nil); w.Code != http.StatusNotFound {
			t.Errorf("expected 404, got %d: %s", w.Code, w.Body.String())
		}
	})

	t.Run("restore and delete bad names", func(t *testing.T) {
		h.write(t, "keep.txt", "keep")
		cases := []struct {
			names []string
			want  int
		}{
			{nil, http.StatusBadRequest},
			{[]string{"../keep.txt"}, http.StatusBadRequest},
			{[]string{".."}, http.StatusBadRequest},
			{[]string{"unknown"}, http.StatusNotFound},
		}
		for _, route := range []string{"/api/v1/trash/restore", "/api/v1/trash/delete"} {
			for _, tc := range cases {
				w := h.do(http.MethodPost, route, map[string]any{"items": refs(tc.names...)})
				if w.Code != tc.want {
					t.Errorf("%s %v: expected %d, got %d: %s", route, tc.names, tc.want, w.Code, w.Body.String())
				}
			}
			if w := h.do(http.MethodPost, route, map[string]any{"serial": "NOPE", "items": refs("x")}); w.Code != http.StatusNotFound {
				t.Errorf("%s unknown serial: expected 404, got %d", route, w.Code)
			}
		}
		if _, err := os.Stat(filepath.Join(h.filesDir, "keep.txt")); err != nil {
			t.Errorf("a traversal name touched a file outside the trash: %v", err)
		}
	})

	t.Run("list contents errors", func(t *testing.T) {
		h.reset(t)
		name := h.trashAlbum(t)
		cases := []struct {
			query string
			want  int
		}{
			{"trashName=" + url.QueryEscape(name) + "&path=..", http.StatusBadRequest},
			{"trashName=" + url.QueryEscape(name) + "&path=" + url.QueryEscape("/etc"), http.StatusBadRequest},
			{"trashName=" + url.QueryEscape(name) + "&path=cover.jpg", http.StatusBadRequest},
			{"trashName=" + url.QueryEscape(name) + "&path=missing", http.StatusNotFound},
			{"trashName=unknown", http.StatusNotFound},
			{"trashName=", http.StatusBadRequest},
			{"serial=NOPE&trashName=" + url.QueryEscape(name), http.StatusNotFound},
		}
		for _, tc := range cases {
			w := h.do(http.MethodGet, "/api/v1/trash/contents?"+tc.query, nil)
			if w.Code != tc.want {
				t.Errorf("%s: expected %d, got %d: %s", tc.query, tc.want, w.Code, w.Body.String())
			}
		}
	})
}

// TestTrash_LifecycleOperations covers delete, restore, conflict, permanent
// delete, and empty on one DB.
func TestTrash_LifecycleOperations(t *testing.T) {
	h := newHarness(t)

	t.Run("delete on internal storage goes to trash", func(t *testing.T) {
		h.reset(t)
		h.write(t, "docs/notes.txt", "hello")
		h.deleteFile(t, "docs", "notes.txt")

		resp := h.list(t)
		if resp.RetentionDays != storageutil.TrashRetentionDays {
			t.Errorf("retentionDays = %d, want %d", resp.RetentionDays, storageutil.TrashRetentionDays)
		}
		if len(resp.Items) != 1 {
			t.Fatalf("expected 1 trash item, got %+v", resp.Items)
		}
		item := resp.Items[0]
		if item.Name != "notes.txt" || item.OriginalPath != "docs/notes.txt" || item.Size != 5 || item.IsDir {
			t.Errorf("unexpected item %+v", item)
		}
		if !item.ExpiresAt.Equal(item.TrashedAt.AddDate(0, 0, storageutil.TrashRetentionDays)) {
			t.Errorf("expiresAt %v is not trashedAt %v + retention", item.ExpiresAt, item.TrashedAt)
		}
		if w := h.do(http.MethodGet, "/api/v1/files", nil); bytes.Contains(w.Body.Bytes(), []byte(".trash")) {
			t.Errorf("file listing exposes the trash: %s", w.Body.String())
		}
	})

	t.Run("restore", func(t *testing.T) {
		h.reset(t)
		h.write(t, "docs/notes.txt", "hello")
		h.write(t, "album/one.jpg", "1")
		h.deleteFile(t, "docs", "notes.txt")
		h.deleteFile(t, "", "album")

		names := []string{}
		for _, item := range h.list(t).Items {
			names = append(names, item.TrashName)
		}
		w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"serial": "", "items": refs(names...)})
		if w.Code != http.StatusOK {
			t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
		}
		resp := testkit.DecodeJSON[struct {
			RestoredPaths []string `json:"restoredPaths"`
		}](t, w)
		if len(resp.RestoredPaths) != 2 {
			t.Errorf("expected 2 restored paths, got %v", resp.RestoredPaths)
		}
		h.waitFor(t,
			event(eventbus.EventUpload, "docs/notes.txt"),
			event(eventbus.EventNewFolder, "album"),
			event(eventbus.EventTrashChanged, ""),
		)
		if got, err := os.ReadFile(filepath.Join(h.filesDir, "docs", "notes.txt")); err != nil || string(got) != "hello" {
			t.Errorf("notes.txt not restored: %q %v", got, err)
		}
		if _, err := os.Stat(filepath.Join(h.filesDir, "album", "one.jpg")); err != nil {
			t.Errorf("album not restored: %v", err)
		}
		if items := h.list(t).Items; len(items) != 0 {
			t.Errorf("trash should be empty after restore, got %+v", items)
		}
	})

	t.Run("restore occupied path is 409", func(t *testing.T) {
		h.reset(t)
		h.write(t, "a.txt", "old")
		h.deleteFile(t, "", "a.txt")
		h.write(t, "a.txt", "new")
		name := h.list(t).Items[0].TrashName

		w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": refs(name)})
		if w.Code != http.StatusConflict {
			t.Fatalf("expected 409, got %d: %s", w.Code, w.Body.String())
		}
		if got, _ := os.ReadFile(filepath.Join(h.filesDir, "a.txt")); string(got) != "new" {
			t.Errorf("restore overwrote the file now at a.txt: %q", got)
		}
	})

	t.Run("delete permanently", func(t *testing.T) {
		h.reset(t)
		h.write(t, "a.txt", "a")
		h.write(t, "b.txt", "b")
		h.deleteFile(t, "", "a.txt")
		h.deleteFile(t, "", "b.txt")

		var target string
		for _, item := range h.list(t).Items {
			if item.Name == "a.txt" {
				target = item.TrashName
			}
		}
		w := h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": refs(target)})
		if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":1`)) {
			t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
		}
		h.waitFor(t, event(eventbus.EventTrashChanged, ""))
		items := h.list(t).Items
		if len(items) != 1 || items[0].Name != "b.txt" {
			t.Errorf("expected only b.txt left, got %+v", items)
		}
	})

	t.Run("empty", func(t *testing.T) {
		h.reset(t)
		h.write(t, "a.txt", "a")
		h.write(t, "dir/b.txt", "b")
		h.deleteFile(t, "", "a.txt")
		h.deleteFile(t, "", "dir")

		w := h.do(http.MethodPost, "/api/v1/trash/empty", map[string]any{"serial": ""})
		if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":2`)) {
			t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
		}
		h.waitFor(t, event(eventbus.EventTrashChanged, ""))
		if items := h.list(t).Items; len(items) != 0 {
			t.Errorf("trash not empty: %+v", items)
		}
		if w := h.do(http.MethodPost, "/api/v1/trash/empty", nil); w.Code != http.StatusBadRequest {
			t.Errorf("empty with no body: expected 400, got %d", w.Code)
		}
	})
}

// TestTrash_NestedOperations covers listing contents, nested restore, nested
// conflicts, and nested permanent delete on one DB.
func TestTrash_NestedOperations(t *testing.T) {
	h := newHarness(t)

	t.Run("list contents", func(t *testing.T) {
		h.reset(t)
		name := h.trashAlbum(t)
		expires := h.list(t).Items[0].ExpiresAt

		root := h.contents(t, name, "")
		if root.OriginalPath != "pics/album" || !root.ExpiresAt.Equal(expires) || len(root.Items) != 2 {
			t.Fatalf("unexpected root listing %+v", root)
		}
		if got := root.Items[0]; got.Name != "2024" || got.Path != "2024" || !got.IsDir || got.Size != 1 {
			t.Errorf("unexpected folder entry %+v", got)
		}
		sub := h.contents(t, name, root.Items[0].Path)
		if sub.OriginalPath != "pics/album/2024" || len(sub.Items) != 1 || sub.Items[0].Path != "2024/one.jpg" {
			t.Errorf("unexpected subfolder listing %+v", sub)
		}
	})

	t.Run("restore nested item", func(t *testing.T) {
		h.reset(t)
		name := h.trashAlbum(t)

		w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": []map[string]string{
			{"trashName": name, "path": "2024"},
			{"trashName": name, "path": "cover.jpg"},
		}})
		if w.Code != http.StatusOK {
			t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
		}
		h.waitFor(t,
			event(eventbus.EventNewFolder, "pics/album/2024"),
			event(eventbus.EventUpload, "pics/album/cover.jpg"),
			event(eventbus.EventTrashChanged, ""),
		)
		if _, err := os.Stat(filepath.Join(h.filesDir, "pics", "album", "2024", "one.jpg")); err != nil {
			t.Errorf("nested folder not restored: %v", err)
		}
		if items := h.list(t).Items; len(items) != 1 || items[0].TrashName != name {
			t.Errorf("the trashed folder should stay in the trash, got %+v", items)
		}
		w = h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": []map[string]string{{"trashName": name, "path": "2024"}}})
		if w.Code != http.StatusNotFound {
			t.Errorf("restoring a child already restored: expected 404, got %d: %s", w.Code, w.Body.String())
		}
	})

	t.Run("nested conflicts are 409", func(t *testing.T) {
		h.reset(t)
		name := h.trashAlbum(t)
		h.write(t, "pics/album/cover.jpg", "new")

		batches := [][]map[string]string{
			{{"trashName": name, "path": "cover.jpg"}},
			{{"trashName": name, "path": "2024"}, {"trashName": name, "path": "2024/one.jpg"}},
			{{"trashName": name}, {"trashName": name, "path": "2024"}},
		}
		for _, batch := range batches {
			w := h.do(http.MethodPost, "/api/v1/trash/restore", map[string]any{"items": batch})
			if w.Code != http.StatusConflict {
				t.Errorf("%v: expected 409, got %d: %s", batch, w.Code, w.Body.String())
			}
		}
		if got, _ := os.ReadFile(filepath.Join(h.filesDir, "pics", "album", "cover.jpg")); string(got) != "new" {
			t.Errorf("restore overwrote cover.jpg: %q", got)
		}
		if _, err := os.Stat(filepath.Join(h.filesDir, "pics", "album", "2024")); !os.IsNotExist(err) {
			t.Errorf("a conflicting batch restored something: %v", err)
		}
	})

	t.Run("delete nested item permanently", func(t *testing.T) {
		h.reset(t)
		name := h.trashAlbum(t)

		w := h.do(http.MethodPost, "/api/v1/trash/delete", map[string]any{"items": []map[string]string{{"trashName": name, "path": "2024/one.jpg"}}})
		if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":1`)) {
			t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
		}
		h.waitFor(t, event(eventbus.EventTrashChanged, ""))
		if sub := h.contents(t, name, "2024"); len(sub.Items) != 0 {
			t.Errorf("nested file not deleted: %+v", sub.Items)
		}
		if root := h.contents(t, name, ""); len(root.Items) != 2 {
			t.Errorf("the rest of the folder should stay: %+v", root.Items)
		}
	})
}

// TestTrash_Photos verifies Recently deleted listings and private visibility (#4180).
func TestTrash_Photos(t *testing.T) {
	h := newHarness(t)

	t.Run("lists readable photos", func(t *testing.T) {
		h.reset(t)
		admin := *h.principal
		bob := h.user(t, "photos-bob", map[string]accessutil.Level{"bob": accessutil.Write})
		h.write(t, "bob/beach.jpg", "b")
		h.write(t, "bob/notes.txt", "n")
		h.as(bob)
		h.deleteFile(t, "bob", "beach.jpg")
		h.deleteFile(t, "bob", "notes.txt")
		h.as(admin)
		album := h.trashAlbum(t)

		photos := func() []string {
			t.Helper()
			w := h.do(http.MethodGet, "/api/v1/trash/photos", nil)
			if w.Code != http.StatusOK {
				t.Fatalf("photos returned %d: %s", w.Code, w.Body.String())
			}
			resp := testkit.DecodeJSON[struct {
				RetentionDays int `json:"retentionDays"`
				Photos        []struct {
					TrashName    string `json:"trashName"`
					Path         string `json:"path"`
					OriginalPath string `json:"originalPath"`
				} `json:"photos"`
			}](t, w)
			if resp.RetentionDays <= 0 {
				t.Errorf("retentionDays = %d", resp.RetentionDays)
			}
			var got []string
			for _, p := range resp.Photos {
				if p.Path != "" && p.TrashName != album {
					t.Errorf("%s is inside %q, want the album's trash name", p.OriginalPath, p.TrashName)
				}
				got = append(got, p.OriginalPath)
			}
			slices.Sort(got)
			return got
		}

		if got, want := photos(), []string{"bob/beach.jpg", "pics/album/2024/one.jpg", "pics/album/cover.jpg"}; !slices.Equal(got, want) {
			t.Errorf("the admin sees %v, want %v", got, want)
		}
		h.as(bob)
		if got, want := photos(), []string{"bob/beach.jpg"}; !slices.Equal(got, want) {
			t.Errorf("bob sees %v, want %v", got, want)
		}
	})

	t.Run("private visibility", func(t *testing.T) {
		h.reset(t)
		admin := *h.principal
		bob := h.user(t, "priv-bob", map[string]accessutil.Level{"bob": accessutil.Write})
		h.write(t, "bob/public.jpg", "p")
		h.write(t, "bob/secret.jpg", "s")
		h.write(t, "bob/dir/hidden.jpg", "h")
		ctx := context.Background()
		for _, rel := range []string{"bob/secret.jpg", "bob/dir/hidden.jpg"} {
			if err := h.database.Queries.MarkPhotoVisibility(ctx, db.MarkPhotoVisibilityParams{
				UserID:  bob.UserID,
				RelPath: rel,
				State:   visibilityutil.StatePrivate,
			}); err != nil {
				t.Fatal(err)
			}
		}

		h.as(bob)
		h.deleteFile(t, "bob", "public.jpg")
		h.deleteFile(t, "bob", "secret.jpg")
		h.deleteFile(t, "bob", "dir")

		listed := func() []string {
			t.Helper()
			w := h.do(http.MethodGet, "/api/v1/trash/photos", nil)
			if w.Code != http.StatusOK {
				t.Fatalf("photos returned %d: %s", w.Code, w.Body.String())
			}
			resp := testkit.DecodeJSON[struct {
				Photos []struct {
					OriginalPath string `json:"originalPath"`
				} `json:"photos"`
			}](t, w)
			got := make([]string, 0, len(resp.Photos))
			for _, p := range resp.Photos {
				got = append(got, p.OriginalPath)
			}
			slices.Sort(got)
			return got
		}

		if got, want := listed(), []string{"bob/public.jpg"}; !slices.Equal(got, want) {
			t.Errorf("bob locked sees %v, want %v", got, want)
		}
		*h.privateUnlocked = true
		if got, want := listed(), []string{"bob/dir/hidden.jpg", "bob/public.jpg", "bob/secret.jpg"}; !slices.Equal(got, want) {
			t.Errorf("bob unlocked sees %v, want %v", got, want)
		}
		*h.privateUnlocked = false
		h.as(admin)
		if got, want := listed(), []string{"bob/dir/hidden.jpg", "bob/public.jpg", "bob/secret.jpg"}; !slices.Equal(got, want) {
			t.Errorf("admin sees %v, want %v", got, want)
		}
	})
}

// TestFinishDelete_LogsCleanupErrors verifies FinishDelete tolerates and logs
// database errors during post-delete cleanup without failing or panicking.
func TestFinishDelete_LogsCleanupErrors(t *testing.T) {
	sqlDB, err := sql.Open("pgx", "postgres://127.0.0.1:1/invalid")
	if err != nil {
		t.Fatal(err)
	}
	_ = sqlDB.Close()

	var bg sync.WaitGroup
	err = trash.FinishDelete(trash.FinishDeleteParams{
		Background: &bg,
		Database:   &db.DatabaseSqlc{Db: sqlDB, Queries: db.New(sqlDB)},
		Serial:     "",
		RootDir:    "docs",
		FilePaths:  []string{"a.txt"},
	})
	bg.Wait()
	if err != nil {
		t.Fatalf("FinishDelete returned %v, want nil when only DB cleanup fails", err)
	}
}

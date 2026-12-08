package v0_trash_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_files "github.com/autobutler-org/quark/internal/server/api/v0/files"
	v0_trash "github.com/autobutler-org/quark/internal/server/api/v0/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// fakeDetector reports one internal device mounted at a temp directory.
type fakeDetector struct {
	mountPoint string
}

func (f *fakeDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Test Device", MountPoint: f.mountPoint, IsInternal: true}}, nil
}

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
	engine   *gin.Engine
	filesDir string
	// files is the internal drive's namespace, for trashing behind the API's
	// back.
	files    *vfs.StorageServiceVFS
	events   <-chan eventbus.Event
	database *db.DatabaseSqlc
	// principal is who requests act as; it starts as an admin and as()
	// switches it.
	principal       *accessutil.Principal
	privateUnlocked *bool
}

// newHarness mounts the trash and files routers over an internal device in a
// temp directory and a migrated database, and subscribes to the event bus they
// publish on.
func newHarness(t *testing.T) harness {
	t.Helper()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	events, unsub := bus.Subscribe("trash-test")
	t.Cleanup(unsub)
	database := dbtest.NewDB(t)
	svc := storageutil.NewStorageService(&fakeDetector{mountPoint: mountPoint})
	files := vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, files); err != nil {
		t.Fatal(err)
	}
	deps := deputil.NewDependencies().
		WithStorageService(svc).
		WithVFSRegistry(registry).
		WithEventBus(bus).
		WithDatabase(database)

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	system := accessutil.System
	principal := &system
	privateUnlocked := new(bool)
	engine.Use(func(c *gin.Context) {
		c = ctxutil.With(c, "deps", deps)
		c = ctxutil.With(c, "principal", *principal)
		c = ctxutil.With(c, "privateUnlocked", *privateUnlocked)
		c.Next()
	})
	group := engine.Group("/api/v0")
	serverutil.RegisterRouterWithGroup(group, v0_trash.NewRouter())
	serverutil.RegisterRouterWithGroup(group, v0_files.NewRouter())
	return harness{
		engine: engine, filesDir: filesDir, files: files,
		events: events, database: database, principal: principal,
		privateUnlocked: privateUnlocked,
	}
}

// rows lists every access row's path, sorted.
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
	return paths
}

// trashNameOf finds the trash name of the item trashed from originalPath.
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

// Access rows follow an item into the trash, back out on restore, and are
// gone once it is deleted for good or the trash is emptied (#1905).
func TestAccessRowsFollowTheTrash(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	user, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"docs/notes.txt", "album", "album/one.jpg"} {
		if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: rel, UserID: sql.NullInt64{Int64: user.ID, Valid: true}, Level: "owner",
		}); err != nil {
			t.Fatal(err)
		}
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

	if w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(notes)}); w.Code != http.StatusOK {
		t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
	}
	expectRows("restoring", "docs/notes.txt", ".trash/"+album, ".trash/"+album+"/one.jpg")

	h.deleteFile(t, "docs", "notes.txt")
	notes = h.trashNameOf(t, "docs/notes.txt")
	if w := h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(notes)}); w.Code != http.StatusOK {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	expectRows("deleting for good", ".trash/"+album, ".trash/"+album+"/one.jpg")

	// A new file at the old path starts with nothing.
	h.write(t, "docs/notes.txt", "again")
	if w := h.do(http.MethodPost, "/api/v0/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK {
		t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
	}
	expectRows("emptying")
}

// The single-admin regression: trashing, restoring and deleting as an admin
// never writes a row.
func TestTrashWritesNoAccessRowsForAnAdmin(t *testing.T) {
	h := newHarness(t)
	h.write(t, "a.txt", "a")
	h.write(t, "dir/b.txt", "b")
	h.deleteFile(t, "", "a.txt")
	h.deleteFile(t, "", "dir")

	if w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(h.trashNameOf(t, "a.txt"))}); w.Code != http.StatusOK {
		t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(h.trashNameOf(t, "dir"))}); w.Code != http.StatusOK {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	h.deleteFile(t, "", "a.txt")
	if w := h.do(http.MethodPost, "/api/v0/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK {
		t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
	}
	if got := h.rows(t); len(got) != 0 {
		t.Errorf("path_access rows after admin trash operations = %v, want none", got)
	}
}

// as switches who the harness's requests act as.
func (h harness) as(principal accessutil.Principal) {
	*h.principal = principal
}

// user creates an account holding the given grants and returns it as a
// principal.
func (h harness) user(t *testing.T, name string, grants map[string]accessutil.Level) accessutil.Principal {
	t.Helper()
	ctx := context.Background()
	created, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: name, PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	for rel, level := range grants {
		if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: rel, UserID: sql.NullInt64{Int64: created.ID, Valid: true}, Level: level.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	return accessutil.Principal{UserID: created.ID}
}

// originals lists where the trash the current principal sees came from,
// sorted.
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

// Two users each see only their own trash; an admin sees both (#1905).
func TestTrashIsPerUser(t *testing.T) {
	h := newHarness(t)
	admin := *h.principal
	bob := h.user(t, "bob", map[string]accessutil.Level{"bob": accessutil.Write})
	eve := h.user(t, "eve", map[string]accessutil.Level{"eve": accessutil.Write})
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
		"eve restoring bob's file": h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(bobFile)}),
		"eve deleting bob's file":  h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(bobFile)}),
		"eve opening bob's folder": h.do(http.MethodGet, "/api/v0/trash/contents?trashName="+url.QueryEscape(bobDir), nil),
	})
	w := h.do(http.MethodPost, "/api/v0/trash/empty", map[string]any{"serial": ""})
	if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":1`)) {
		t.Fatalf("eve's empty returned %d: %s", w.Code, w.Body.String())
	}

	h.as(admin)
	if got, want := h.originals(t), []string{"bob/a.txt", "bob/dir"}; !slices.Equal(got, want) {
		t.Errorf("after eve emptied her trash it holds %v, want %v", got, want)
	}

	h.as(bob)
	expectTrashCodes(t, http.StatusOK, map[string]*httptest.ResponseRecorder{
		"bob opening his folder": h.do(http.MethodGet, "/api/v0/trash/contents?trashName="+url.QueryEscape(bobDir), nil),
		"bob restoring his file": h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(bobFile)}),
	})
}

// In a shared folder a reader sees what was trashed from it but cannot put it
// back or delete it, a writer can do both for someone else's item, and an item
// trashed before the trash was per user is the admin's alone (#1905).
func TestTrashInASharedFolder(t *testing.T) {
	h := newHarness(t)
	admin := *h.principal
	bob := h.user(t, "bob", map[string]accessutil.Level{"shared": accessutil.Write})
	carol := h.user(t, "carol", map[string]accessutil.Level{"shared": accessutil.Read})
	dave := h.user(t, "dave", map[string]accessutil.Level{"shared": accessutil.Write})
	h.write(t, "shared/c.txt", "c")
	h.write(t, "shared/d.txt", "d")
	h.write(t, "shared/legacy.txt", "old")

	h.as(bob)
	h.deleteFile(t, "shared", "c.txt")
	h.deleteFile(t, "shared", "d.txt")
	// A sidecar written before the trash was per user records nobody as having
	// trashed the item.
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
		"the reader restoring": h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(c)}),
		"the reader deleting":  h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(c)}),
	})
	expectTrashCodes(t, http.StatusNotFound, map[string]*httptest.ResponseRecorder{
		"the reader restoring the legacy item": h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(legacy)}),
	})
	if w := h.do(http.MethodPost, "/api/v0/trash/empty", map[string]any{"serial": ""}); w.Code != http.StatusOK ||
		!bytes.Contains(w.Body.Bytes(), []byte(`"deleted":0`)) {
		t.Errorf("the reader's empty returned %d: %s", w.Code, w.Body.String())
	}

	h.as(dave)
	expectTrashCodes(t, http.StatusOK, map[string]*httptest.ResponseRecorder{
		"a writer restoring someone else's item": h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(c)}),
		"a writer deleting someone else's item":  h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(d)}),
	})

	h.as(bob)
	if got := h.originals(t); len(got) != 0 {
		t.Errorf("bob still sees %v; the legacy item is not his to see", got)
	}
	h.as(admin)
	if got, want := h.originals(t), []string{"shared/legacy.txt"}; !slices.Equal(got, want) {
		t.Errorf("the admin sees %v, want %v", got, want)
	}
}

func (h harness) do(method, path string, body any) *httptest.ResponseRecorder {
	var reader *bytes.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		reader = bytes.NewReader(b)
	} else {
		reader = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, path, reader)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	return w
}

func (h harness) write(t *testing.T, rel, content string) {
	t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// deleteFile deletes through DELETE /files the way the file browser does:
// the parent folder as rootDir, the base name as the path. It waits for the
// events the delete publishes in the background — trash_changed, then delete
// with the path relative to the files directory — so a later waitFor cannot be
// satisfied by one of them.
func (h harness) deleteFile(t *testing.T, rootDir, name string) {
	t.Helper()
	w := h.do(http.MethodDelete, "/api/v0/files?rootDir="+rootDir+"&filePaths="+name, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	h.waitFor(t, event(eventbus.EventTrashChanged, ""), event(eventbus.EventDelete, filepath.ToSlash(filepath.Join(rootDir, name))))
}

func (h harness) list(t *testing.T) listResponse {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/trash", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list trash returned %d: %s", w.Code, w.Body.String())
	}
	var resp listResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return resp
}

// waitFor drains events until every wanted kind/path pair has arrived, in any
// order.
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

// refs addresses whole trashed items by name, as restore and delete take them.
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

func TestDeleteOnInternalStorageGoesToTrash(t *testing.T) {
	h := newHarness(t)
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

	// The trash never shows up in a listing, even of the root.
	w := h.do(http.MethodGet, "/api/v0/files", nil)
	if bytes.Contains(w.Body.Bytes(), []byte(".trash")) {
		t.Errorf("file listing exposes the trash: %s", w.Body.String())
	}
}

func TestListTrash_EmptyIsAnArray(t *testing.T) {
	h := newHarness(t)
	w := h.do(http.MethodGet, "/api/v0/trash", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
	}
	if !bytes.Contains(w.Body.Bytes(), []byte(`"items":[]`)) {
		t.Errorf("empty trash should list items as []: %s", w.Body.String())
	}
}

func TestListTrash_UnknownSerialIs404(t *testing.T) {
	h := newHarness(t)
	w := h.do(http.MethodGet, "/api/v0/trash?serial=NOPE", nil)
	if w.Code != http.StatusNotFound {
		t.Errorf("expected 404, got %d: %s", w.Code, w.Body.String())
	}
}

func TestRestore(t *testing.T) {
	h := newHarness(t)
	h.write(t, "docs/notes.txt", "hello")
	h.write(t, "album/one.jpg", "1")
	h.deleteFile(t, "docs", "notes.txt")
	h.deleteFile(t, "", "album")

	names := []string{}
	for _, item := range h.list(t).Items {
		names = append(names, item.TrashName)
	}
	w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"serial": "", "items": refs(names...)})
	if w.Code != http.StatusOK {
		t.Fatalf("restore returned %d: %s", w.Code, w.Body.String())
	}
	var resp struct {
		RestoredPaths []string `json:"restoredPaths"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &resp)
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
}

func TestRestore_OccupiedPathIs409(t *testing.T) {
	h := newHarness(t)
	h.write(t, "a.txt", "old")
	h.deleteFile(t, "", "a.txt")
	h.write(t, "a.txt", "new")
	name := h.list(t).Items[0].TrashName

	w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": refs(name)})
	if w.Code != http.StatusConflict {
		t.Fatalf("expected 409, got %d: %s", w.Code, w.Body.String())
	}
	if got, _ := os.ReadFile(filepath.Join(h.filesDir, "a.txt")); string(got) != "new" {
		t.Errorf("restore overwrote the file now at a.txt: %q", got)
	}
}

func TestRestoreAndDelete_BadNames(t *testing.T) {
	h := newHarness(t)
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
	for _, route := range []string{"/api/v0/trash/restore", "/api/v0/trash/delete"} {
		for _, tc := range cases {
			w := h.do(http.MethodPost, route, map[string]any{"items": refs(tc.names...)})
			if w.Code != tc.want {
				t.Errorf("%s %v: expected %d, got %d: %s", route, tc.names, tc.want, w.Code, w.Body.String())
			}
		}
		w := h.do(http.MethodPost, route, map[string]any{"serial": "NOPE", "items": refs("x")})
		if w.Code != http.StatusNotFound {
			t.Errorf("%s unknown serial: expected 404, got %d", route, w.Code)
		}
	}
	if _, err := os.Stat(filepath.Join(h.filesDir, "keep.txt")); err != nil {
		t.Errorf("a traversal name touched a file outside the trash: %v", err)
	}
}

func TestDeletePermanently(t *testing.T) {
	h := newHarness(t)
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
	w := h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": refs(target)})
	if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":1`)) {
		t.Fatalf("delete returned %d: %s", w.Code, w.Body.String())
	}
	h.waitFor(t, event(eventbus.EventTrashChanged, ""))

	items := h.list(t).Items
	if len(items) != 1 || items[0].Name != "b.txt" {
		t.Errorf("expected only b.txt left, got %+v", items)
	}
}

func TestEmpty(t *testing.T) {
	h := newHarness(t)
	h.write(t, "a.txt", "a")
	h.write(t, "dir/b.txt", "b")
	h.deleteFile(t, "", "a.txt")
	h.deleteFile(t, "", "dir")

	w := h.do(http.MethodPost, "/api/v0/trash/empty", map[string]any{"serial": ""})
	if w.Code != http.StatusOK || !bytes.Contains(w.Body.Bytes(), []byte(`"deleted":2`)) {
		t.Fatalf("empty returned %d: %s", w.Code, w.Body.String())
	}
	h.waitFor(t, event(eventbus.EventTrashChanged, ""))
	if items := h.list(t).Items; len(items) != 0 {
		t.Errorf("trash not empty: %+v", items)
	}

	if w := h.do(http.MethodPost, "/api/v0/trash/empty", nil); w.Code != http.StatusBadRequest {
		t.Errorf("empty with no body: expected 400, got %d", w.Code)
	}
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

// trashAlbum deletes a folder holding a file and a subfolder, returning its
// trash name.
func (h harness) trashAlbum(t *testing.T) string {
	t.Helper()
	h.write(t, "pics/album/cover.jpg", "cover")
	h.write(t, "pics/album/2024/one.jpg", "1")
	h.deleteFile(t, "pics", "album")
	return h.list(t).Items[0].TrashName
}

func (h harness) contents(t *testing.T, trashName, path string) contentsResponse {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/trash/contents?trashName="+url.QueryEscape(trashName)+"&path="+url.QueryEscape(path), nil)
	if w.Code != http.StatusOK {
		t.Fatalf("contents returned %d: %s", w.Code, w.Body.String())
	}
	var resp contentsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return resp
}

func TestListTrashContents(t *testing.T) {
	h := newHarness(t)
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
}

func TestListTrashContents_Errors(t *testing.T) {
	h := newHarness(t)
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
		w := h.do(http.MethodGet, "/api/v0/trash/contents?"+tc.query, nil)
		if w.Code != tc.want {
			t.Errorf("%s: expected %d, got %d: %s", tc.query, tc.want, w.Code, w.Body.String())
		}
	}
}

func TestRestore_NestedItem(t *testing.T) {
	h := newHarness(t)
	name := h.trashAlbum(t)

	w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": []map[string]string{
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

	// The child left the trash with the restore.
	w = h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": []map[string]string{{"trashName": name, "path": "2024"}}})
	if w.Code != http.StatusNotFound {
		t.Errorf("restoring a child already restored: expected 404, got %d: %s", w.Code, w.Body.String())
	}
}

func TestRestore_NestedConflictsAre409(t *testing.T) {
	h := newHarness(t)
	name := h.trashAlbum(t)
	h.write(t, "pics/album/cover.jpg", "new")

	batches := [][]map[string]string{
		{{"trashName": name, "path": "cover.jpg"}},
		{{"trashName": name, "path": "2024"}, {"trashName": name, "path": "2024/one.jpg"}},
		{{"trashName": name}, {"trashName": name, "path": "2024"}},
	}
	for _, batch := range batches {
		w := h.do(http.MethodPost, "/api/v0/trash/restore", map[string]any{"items": batch})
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
}

func TestDeletePermanently_NestedItem(t *testing.T) {
	h := newHarness(t)
	name := h.trashAlbum(t)

	w := h.do(http.MethodPost, "/api/v0/trash/delete", map[string]any{"items": []map[string]string{{"trashName": name, "path": "2024/one.jpg"}}})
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
}

// Recently deleted lists the trash's photos, a trashed folder's included, and
// only the ones whose trashed item the caller sees (#4180).
func TestListTrashPhotos(t *testing.T) {
	h := newHarness(t)
	admin := *h.principal
	bob := h.user(t, "bob", map[string]accessutil.Level{"bob": accessutil.Write})
	h.write(t, "bob/beach.jpg", "b")
	h.write(t, "bob/notes.txt", "n")
	h.as(bob)
	h.deleteFile(t, "bob", "beach.jpg")
	h.deleteFile(t, "bob", "notes.txt")
	h.as(admin)
	album := h.trashAlbum(t)

	photos := func() []string {
		t.Helper()
		w := h.do(http.MethodGet, "/api/v0/trash/photos", nil)
		if w.Code != http.StatusOK {
			t.Fatalf("photos returned %d: %s", w.Code, w.Body.String())
		}
		var resp struct {
			RetentionDays int `json:"retentionDays"`
			Photos        []struct {
				TrashName    string `json:"trashName"`
				Path         string `json:"path"`
				OriginalPath string `json:"originalPath"`
			} `json:"photos"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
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
}

// A trashed private photo stays out of Recently deleted while the account's
// private collection is locked, and appears once unlocked.
func TestListTrashPhotos_PrivateVisibility(t *testing.T) {
	h := newHarness(t)
	admin := *h.principal
	bob := h.user(t, "bob", map[string]accessutil.Level{"bob": accessutil.Write})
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
		w := h.do(http.MethodGet, "/api/v0/trash/photos", nil)
		if w.Code != http.StatusOK {
			t.Fatalf("photos returned %d: %s", w.Code, w.Body.String())
		}
		var resp struct {
			Photos []struct {
				OriginalPath string `json:"originalPath"`
			} `json:"photos"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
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
}

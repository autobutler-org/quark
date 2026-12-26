package photos_test

// cspell:ignore photoexportutil

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

// visibilityCaller is one signed-in account on one session.
type visibilityCaller struct {
	username  string
	principal accessutil.Principal
	sessionID string
	authKey   string
}

// visibilityHarness serves the photo, album, file and thumbnail routes as
// whichever caller is current, so one test can mark photos as one account
// and look at them as another (#3499).
type visibilityHarness struct {
	photoHarness
	current *visibilityCaller
}

func newVisibilityHarness(t *testing.T) (*visibilityHarness, visibilityCaller, visibilityCaller) {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(systemDevice{})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files"}, vfs.NewStorageServiceVFS(svc, "files")); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	newUser := func(name string, admin bool) visibilityCaller {
		raw := make([]byte, 32)
		if _, err := rand.Read(raw); err != nil {
			t.Fatal(err)
		}
		key := base64.StdEncoding.EncodeToString(raw)
		hash, err := authutil.HashKey(key)
		if err != nil {
			t.Fatal(err)
		}
		user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
			Username: name, PasswordHash: "h", RecoveryPhraseHash: "r", AuthKeyHash: hash,
		})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := authutil.SetUserApps(context.Background(), authutil.SetUserAppsParams{
			Database: database, Username: name, Apps: authutil.AllApps(),
		}); err != nil {
			t.Fatal(err)
		}
		return visibilityCaller{
			username:  name,
			principal: accessutil.Principal{UserID: user.ID, IsAdmin: admin},
			sessionID: name + "-session",
			authKey:   key,
		}
	}
	admin := newUser("root", true)
	bob := newUser("bob", false)

	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database})
	queue.Register(jobutil.RegisterParams{Kind: photos.Kind, Handler: photos.NewHandler(photos.NewHandlerParams{
		Database: database, Storage: svc, Registry: registry,
	})})
	photoUnlocks := visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	deps := photos.Deps{
		Database:     database,
		JobQueue:     queue,
		PhotoUnlocks: photoUnlocks,
		Storage:      svc,
		VFSRegistry:  registry,
	}
	h := &visibilityHarness{current: &bob}
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		c = ctxutil.With(c, "principal", h.current.principal)
		c = ctxutil.With(c, "username", h.current.username)
		c = ctxutil.With(c, "sessionID", h.current.sessionID)
		c.Next()
	})
	group := engine.Group("/api/v1")
	serverutil.RegisterRouterWithGroup(group, photos.NewRouter(deps))
	serverutil.RegisterRouterWithGroup(group, files.NewRouter(files.Deps{
		Database:     database,
		PhotoUnlocks: photoUnlocks,
		Storage:      svc,
		VFSRegistry:  registry,
	}))
	serverutil.RegisterRouterWithGroup(group, albums.NewRouter(albums.Deps{
		Database:     database,
		JobQueue:     queue,
		PhotoUnlocks: photoUnlocks,
		Storage:      svc,
		VFSRegistry:  registry,
	}))
	serverutil.RegisterRouterWithGroup(group, thumbnails.NewRouter(thumbnails.Deps{
		Database:     database,
		PhotoUnlocks: photoUnlocks,
		Storage:      svc,
		VFSRegistry:  registry,
	}))

	h.photoHarness = photoHarness{engine: engine, filesDir: filesDir, database: database, deps: deps, userID: bob.principal.UserID}
	for _, rel := range []string{"shared/a.jpg", "shared/b.jpg", "shared/c.jpg"} {
		h.writeJPEG(t, rel)
	}
	h.grant(t, "shared", accessutil.Read)
	return h, admin, bob
}

func (h *visibilityHarness) as(caller *visibilityCaller) { h.current = caller }

func (h *visibilityHarness) mark(t *testing.T, state string, marked bool, rel string, want int) {
	t.Helper()
	body := fmt.Sprintf(`{"state":%q,"marked":%t,"photos":[{"relPath":%q}]}`, state, marked, rel)
	if w := h.do(http.MethodPost, "/api/v1/photos/visibility", body); w.Code != want {
		t.Fatalf("mark %s %s=%t = %d, want %d: %s", rel, state, marked, w.Code, want, w.Body.String())
	}
}

// listed is the paths GET /photos lists, with query added.
func (h *visibilityHarness) listed(t *testing.T, query string) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos?limit=200"+query, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list %s = %d: %s", query, w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	if page.Total != len(page.Photos) {
		t.Errorf("list %s: total %d for %d photos", query, page.Total, len(page.Photos))
	}
	var paths []string
	for _, p := range page.Photos {
		paths = append(paths, p.RelPath)
	}
	slices.Sort(paths)
	return paths
}

// served checks every route that hands out a photo's bytes or details.
func (h *visibilityHarness) served(t *testing.T, rel string, want int) {
	t.Helper()
	for _, path := range []string{
		"/api/v1/photos/metadata?relPath=" + rel,
		"/api/v1/files/download?filePath=" + rel,
		"/api/v1/files/stat?filePath=" + rel,
		"/api/v1/thumbnails/" + rel,
	} {
		if w := h.do(http.MethodGet, path, ""); w.Code != want {
			t.Errorf("%s as %s = %d, want %d", path, h.current.username, w.Code, want)
		}
	}
	w := h.do(http.MethodPost, "/api/v1/files/download-token?filePath="+rel, "")
	if want == http.StatusOK && w.Code != http.StatusOK || want != http.StatusOK && w.Code == http.StatusOK {
		t.Errorf("download token for %s as %s = %d, want %d", rel, h.current.username, w.Code, want)
	}
}

// The owner's rule (#3499): a mark only ever changes the marking account's
// own view. bob archives one photo and makes another private; the admin, who
// marked nothing, still lists, opens and downloads all three, while bob's own
// view leaves them out until he removes the mark or unlocks.
func TestVisibility_MarksChangeOnlyTheMarkersView(t *testing.T) {
	h, admin, bob := newVisibilityHarness(t)
	all := []string{"shared/a.jpg", "shared/b.jpg", "shared/c.jpg"}

	h.as(&bob)
	h.mark(t, "archived", true, "shared/a.jpg", http.StatusOK)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)

	if got := h.listed(t, ""); !slices.Equal(got, []string{"shared/c.jpg"}) {
		t.Errorf("bob's library = %v, want only c", got)
	}
	if got := h.listed(t, "&q=a"); len(got) != 0 {
		t.Errorf("bob's photo search for a = %v, want nothing: an archived photo is out of search", got)
	}
	if got := h.listed(t, "&collection=archived"); !slices.Equal(got, []string{"shared/a.jpg"}) {
		t.Errorf("bob's archive = %v, want a", got)
	}
	if w := h.do(http.MethodGet, "/api/v1/photos?collection=private", ""); w.Code != http.StatusForbidden {
		t.Errorf("bob's locked private collection = %d, want 403", w.Code)
	}
	// Archived is out of the library, not hidden: it is still served.
	h.served(t, "shared/a.jpg", http.StatusOK)
	h.served(t, "shared/b.jpg", http.StatusNotFound)

	h.as(&admin)
	if got := h.listed(t, ""); !slices.Equal(got, all) {
		t.Errorf("admin's library = %v, want all three: bob's marks are bob's alone", got)
	}
	h.served(t, "shared/a.jpg", http.StatusOK)
	h.served(t, "shared/b.jpg", http.StatusOK)
	w := h.do(http.MethodGet, "/api/v1/photos/metadata?relPath=shared/b.jpg", "")
	if strings.Contains(w.Body.String(), `"private":true`) {
		t.Errorf("admin's metadata reports bob's private mark: %s", w.Body.String())
	}
	// An admin's own marks still apply to the admin.
	h.mark(t, "archived", true, "shared/c.jpg", http.StatusOK)
	if got := h.listed(t, ""); !slices.Equal(got, []string{"shared/a.jpg", "shared/b.jpg"}) {
		t.Errorf("admin's library after archiving c = %v, want a and b", got)
	}

	// The private collection opens only with bob's own password, on his
	// session alone.
	h.as(&bob)
	if w := h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+admin.authKey+`"}`); w.Code != http.StatusForbidden {
		t.Errorf("unlock with another account's key = %d, want 403", w.Code)
	}
	h.mark(t, "private", false, "shared/b.jpg", http.StatusForbidden)
	if w := h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+bob.authKey+`"}`); w.Code != http.StatusOK {
		t.Fatalf("unlock = %d: %s", w.Code, w.Body.String())
	}
	if got := h.listed(t, "&collection=private"); !slices.Equal(got, []string{"shared/b.jpg"}) {
		t.Errorf("bob's unlocked private collection = %v, want b", got)
	}
	h.served(t, "shared/b.jpg", http.StatusOK)
	if got := h.listed(t, ""); !slices.Equal(got, []string{"shared/c.jpg"}) {
		t.Errorf("bob's library while unlocked = %v, want only c: a private photo stays out of it", got)
	}
	otherSession := bob
	otherSession.sessionID = "bob-phone"
	h.as(&otherSession)
	h.served(t, "shared/b.jpg", http.StatusNotFound)

	// Locking closes it again; removing the marks restores exactly what was.
	h.as(&bob)
	if w := h.do(http.MethodPost, "/api/v1/photos/private/lock", ""); w.Code != http.StatusOK {
		t.Fatalf("lock = %d", w.Code)
	}
	h.served(t, "shared/b.jpg", http.StatusNotFound)
	h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+bob.authKey+`"}`)
	h.mark(t, "private", false, "shared/b.jpg", http.StatusOK)
	h.mark(t, "archived", false, "shared/a.jpg", http.StatusOK)
	h.do(http.MethodPost, "/api/v1/photos/private/lock", "")
	if got := h.listed(t, ""); !slices.Equal(got, all) {
		t.Errorf("bob's library after removing the marks = %v, want all three", got)
	}
}

// The album rule (#3499): an archived photo stays in the albums it is in, a
// private one leaves them and their counts, and the album rows are untouched
// throughout.
func TestVisibility_Albums(t *testing.T) {
	h, _, bob := newVisibilityHarness(t)
	h.as(&bob)
	w := h.do(http.MethodPost, "/api/v1/albums", `{"name":"Trip"}`)
	var album albums.AlbumJSON
	if err := json.Unmarshal(w.Body.Bytes(), &album); err != nil || album.ID == 0 {
		t.Fatalf("create album = %d %s", w.Code, w.Body.String())
	}
	for _, rel := range []string{"shared/a.jpg", "shared/b.jpg", "shared/c.jpg"} {
		if w := h.do(http.MethodPost, fmt.Sprintf("/api/v1/albums/%d/items", album.ID), `{"relPath":"`+rel+`"}`); w.Code >= 300 {
			t.Fatalf("add %s = %d %s", rel, w.Code, w.Body.String())
		}
	}
	h.mark(t, "archived", true, "shared/a.jpg", http.StatusOK)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)

	w = h.do(http.MethodGet, fmt.Sprintf("/api/v1/albums/%d/items", album.ID), "")
	var items []albums.AlbumItemJSON
	if err := json.Unmarshal(w.Body.Bytes(), &items); err != nil {
		t.Fatal(err)
	}
	var paths []string
	for _, item := range items {
		paths = append(paths, item.RelPath)
	}
	slices.Sort(paths)
	if !slices.Equal(paths, []string{"shared/a.jpg", "shared/c.jpg"}) {
		t.Errorf("album items = %v, want a (archived stays) and c", paths)
	}
	w = h.do(http.MethodGet, fmt.Sprintf("/api/v1/albums/%d", album.ID), "")
	if err := json.Unmarshal(w.Body.Bytes(), &album); err != nil || album.ItemCount != 2 {
		t.Errorf("album count = %d (%s), want 2", album.ItemCount, w.Body.String())
	}
	n, err := h.database.Queries.CountAlbumItems(context.Background(), album.ID)
	if err != nil || n != 3 {
		t.Errorf("album rows = %d, %v, want all 3 untouched", n, err)
	}
}

// A mark follows its photo into the trash and back, so a restore never puts
// a private photo back in its owner's library (#3499).
func TestVisibility_FollowsTheTrash(t *testing.T) {
	h, _, bob := newVisibilityHarness(t)
	// bob needs write to trash and restore.
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: bob.principal.UserID, Valid: true}, Level: accessutil.Write.String(),
	}); err != nil {
		t.Fatal(err)
	}
	h.as(&bob)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)
	_, err := accessutil.MoveRows(accessutil.MoveRowsParams{
		Ctx: context.Background(), Database: h.database,
		OldPath: "shared/b.jpg", NewPath: ".trash/b-1/b.jpg",
	})
	if err != nil {
		t.Fatal(err)
	}
	rows, err := h.database.Queries.ListPhotoVisibility(context.Background(), bob.principal.UserID)
	if err != nil || len(rows) != 1 || rows[0].RelPath != ".trash/b-1/b.jpg" {
		t.Fatalf("marks after trashing = %+v, %v, want b's mark in the trash", rows, err)
	}
	if _, err := accessutil.DeleteRows(accessutil.DeleteRowsParams{
		Ctx: context.Background(), Database: h.database, Paths: []string{".trash/b-1"},
	}); err != nil {
		t.Fatal(err)
	}
	if rows, _ := h.database.Queries.ListPhotoVisibility(context.Background(), bob.principal.UserID); len(rows) != 0 {
		t.Errorf("marks after deleting for good = %+v, want none", rows)
	}
}

// A locked private photo's paired clip cannot be exported out from under the
// lock; once unlocked, the exported clip is private too (#3499).
func TestVisibility_ClipExport(t *testing.T) {
	h, _, bob := newVisibilityHarness(t)
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: bob.principal.UserID, Valid: true}, Level: accessutil.Write.String(),
	}); err != nil {
		t.Fatal(err)
	}
	h.writeJPEG(t, "shared/b.mov") // any bytes stand in for the clip
	h.as(&bob)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)
	h.mark(t, "private", true, "shared/b.mov", http.StatusOK)
	body := `{"relPath":"shared/b.jpg","destDir":"shared"}`
	if w := h.do(http.MethodPost, "/api/v1/photos/export-clip", body); w.Code != http.StatusNotFound {
		t.Fatalf("export clip while locked = %d, want 404: %s", w.Code, w.Body.String())
	}
	h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+bob.authKey+`"}`)
	w := h.do(http.MethodPost, "/api/v1/photos/export-clip", body)
	if w.Code != http.StatusOK {
		t.Fatalf("export clip while unlocked = %d: %s", w.Code, w.Body.String())
	}
	var exported struct {
		RelPath string `json:"relPath"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &exported); err != nil {
		t.Fatal(err)
	}
	view, err := h.database.Queries.ListPhotoVisibility(context.Background(), bob.principal.UserID)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.ContainsFunc(view, func(row db.ListPhotoVisibilityRow) bool {
		return row.RelPath == exported.RelPath && row.State == "private"
	}) {
		t.Errorf("exported clip %s is not private: %+v", exported.RelPath, view)
	}
}

// Locked private photos cannot be exported (GET download, single-photo POST,
// or multi-photo POST); once unlocked, single-photo exports carry both private
// and archived marks onto the exported file, including across drives.
func TestVisibility_PhotoExport(t *testing.T) {
	h, admin, bob := newVisibilityHarness(t)
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: bob.principal.UserID, Valid: true}, Level: accessutil.Write.String(),
	}); err != nil {
		t.Fatal(err)
	}
	h.as(&bob)
	h.mark(t, "archived", true, "shared/a.jpg", http.StatusOK)
	h.mark(t, "private", true, "shared/b.jpg", http.StatusOK)

	// Locked: GET download, single-photo POST, and multi-photo POST all refuse with 404.
	if w := h.do(http.MethodGet, "/api/v1/photos/export?relPath=shared/b.jpg&format=jpeg", ""); w.Code != http.StatusNotFound {
		t.Errorf("GET export locked private = %d, want 404", w.Code)
	}
	if code, got := h.export(t, map[string]any{
		"photos":  exportPhotoRefs("shared/b.jpg"),
		"options": map[string]any{"format": "jpeg"},
	}); code != http.StatusNotFound {
		t.Errorf("POST single export locked private = %d %v, want 404", code, got)
	}
	if code, got := h.export(t, map[string]any{
		"photos":  exportPhotoRefs("shared/a.jpg", "shared/b.jpg"),
		"options": map[string]any{"format": "jpeg"},
	}); code != http.StatusNotFound {
		t.Errorf("POST batch export locked private = %d %v, want 404", code, got)
	}

	// Unlock Bob's private collection: GET and single-photo POST now succeed,
	// and both private and archived marks propagate onto the exported files.
	if w := h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+bob.authKey+`"}`); w.Code != http.StatusOK {
		t.Fatalf("unlock = %d: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodGet, "/api/v1/photos/export?relPath=shared/b.jpg&format=jpeg", ""); w.Code != http.StatusOK {
		t.Errorf("GET export unlocked private = %d, want 200", w.Code)
	}
	code, privGot := h.export(t, map[string]any{
		"photos":  exportPhotoRefs("shared/b.jpg"),
		"options": map[string]any{"format": "jpeg"},
	})
	if code != http.StatusOK {
		t.Fatalf("POST export unlocked private = %d %v", code, privGot)
	}
	code, archGot := h.export(t, map[string]any{
		"photos":  exportPhotoRefs("shared/a.jpg"),
		"options": map[string]any{"format": "jpeg"},
	})
	if code != http.StatusOK {
		t.Fatalf("POST export archived = %d %v", code, archGot)
	}

	rows, err := h.database.Queries.ListPhotoVisibility(context.Background(), bob.principal.UserID)
	if err != nil {
		t.Fatal(err)
	}
	privPath := privGot["relPath"].(string)
	archPath := archGot["relPath"].(string)
	if !slices.ContainsFunc(rows, func(r db.ListPhotoVisibilityRow) bool {
		return r.DeviceSerial == "" && r.RelPath == privPath && r.State == "private"
	}) {
		t.Errorf("exported private photo %s lost private mark: %+v", privPath, rows)
	}
	if !slices.ContainsFunc(rows, func(r db.ListPhotoVisibilityRow) bool {
		return r.DeviceSerial == "" && r.RelPath == archPath && r.State == "archived"
	}) {
		t.Errorf("exported archived photo %s lost archived mark: %+v", archPath, rows)
	}

	// Cross-serial export carries the mark onto the destination device serial.
	const usbSerial = "usb-export"
	usbFS := vfstest.NewMemVFS(vfs.FilesNamespace(usbSerial))
	if err := usbFS.MkdirAll(context.Background(), "out"); err != nil {
		t.Fatal(err)
	}
	if err := h.deps.VFSRegistry.Register(vfs.Namespace{ID: vfs.FilesNamespace(usbSerial)}, usbFS); err != nil {
		t.Fatal(err)
	}
	h.as(&admin)
	h.mark(t, "private", true, "shared/c.jpg", http.StatusOK)
	if w := h.do(http.MethodPost, "/api/v1/photos/private/unlock", `{"password":"`+admin.authKey+`"}`); w.Code != http.StatusOK {
		t.Fatalf("admin unlock = %d: %s", w.Code, w.Body.String())
	}
	code, usbGot := h.export(t, map[string]any{
		"photos":  exportPhotoRefs("shared/c.jpg"),
		"options": map[string]any{"format": "jpeg"},
		"folder":  map[string]any{"serial": usbSerial, "relPath": "out"},
	})
	if code != http.StatusOK {
		t.Fatalf("cross-serial export = %d %v", code, usbGot)
	}
	rows, err = h.database.Queries.ListPhotoVisibility(context.Background(), admin.principal.UserID)
	if err != nil {
		t.Fatal(err)
	}
	usbPath := usbGot["relPath"].(string)
	if !slices.ContainsFunc(rows, func(r db.ListPhotoVisibilityRow) bool {
		return r.DeviceSerial == usbSerial && r.RelPath == usbPath && r.State == "private"
	}) {
		t.Errorf("cross-serial exported photo %s:%s lost private mark: %+v", usbSerial, usbPath, rows)
	}
}

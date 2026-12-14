package thumbnails_test

import (
	"context"
	"database/sql"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// systemDevice is the internal drive at "/", whose files directory is the one
// storageutil.GetFilesDir resolves under HOME, the same directory the
// thumbnail handler falls back to.
type systemDevice struct{}

func (systemDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// thumbnailHarness serves thumbnails over a real files directory and a
// migrated database, acting as whoever principal names (#1904).
type thumbnailHarness struct {
	engine          *gin.Engine
	filesDir        string
	database        *db.DatabaseSqlc
	userID          int64
	principal       *accessutil.Principal
	privateUnlocked *bool
	// display makes requests come in on a photo frame's display session.
	display *bool
	// nowPlaying is the store the router reads a frame's track from.
	nowPlaying *music.NowPlayingStore
}

// newThumbnailHarness builds the engine over the internal drive's namespace,
// the storage service's, as the server registers it.
func newThumbnailHarness(t *testing.T) thumbnailHarness {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(systemDevice{})
	database := dbtest.NewDB(t)
	user, err := database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	system := accessutil.System
	principal := &system
	privateUnlocked := new(bool)
	display := new(bool)
	nowPlaying := music.NewNowPlayingStore()

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "privateUnlocked", *privateUnlocked)
			c = ctxutil.With(c, apiutil.DisplaySessionKey, *display)
			c.Next()
		}),
		testkit.WithRouter(thumbnails.NewRouter(thumbnails.Deps{
			Database:    database,
			NowPlaying:  nowPlaying,
			Storage:     svc,
			VFSRegistry: registry,
		})),
	)
	return thumbnailHarness{
		engine: engine, filesDir: filesDir, database: database,
		userID: user.ID, principal: principal, privateUnlocked: privateUnlocked,
		display: display, nowPlaying: nowPlaying,
	}
}

// trash moves rel into the internal drive's trash through its namespace and
// returns the trash name it took.
func (h thumbnailHarness) trash(t *testing.T, rel string) string {
	t.Helper()
	return h.trashWith(t, rel, vfs.TrashOptions{})
}

func (h thumbnailHarness) trashWith(t *testing.T, rel string, opts vfs.TrashOptions) string {
	t.Helper()
	files := vfs.NewStorageServiceVFS(storageutil.NewStorageService(systemDevice{}), vfs.FilesNamespace(""))
	trashed, err := files.Trash(context.Background(), []string{rel}, opts)
	if err != nil || len(trashed) != 1 {
		t.Fatalf("trashing %s: %v, %+v", rel, err, trashed)
	}
	return trashed[0].TrashName
}

func (h thumbnailHarness) createUser(t *testing.T, name string) int64 {
	t.Helper()
	user, err := h.database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: name, PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID
}

func (h thumbnailHarness) asUserID(id int64) { *h.principal = accessutil.Principal{UserID: id} }

func (h thumbnailHarness) asUser()  { *h.principal = accessutil.Principal{UserID: h.userID} }
func (h thumbnailHarness) asAdmin() { *h.principal = accessutil.System }

func (h thumbnailHarness) get(path string) int {
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
	return w.Code
}

func (h thumbnailHarness) grantRead(t *testing.T, rel string) {
	t.Helper()
	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: rel,
		UserID:  sql.NullInt64{Int64: h.userID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
}

func writeJPEG(t *testing.T, filesDir, rel string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	f, err := os.Create(full)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err := jpeg.Encode(f, image.NewRGBA(image.Rect(0, 0, 8, 8)), nil); err != nil {
		t.Fatal(err)
	}
}

// TestThumbnailAccess: a non-admin gets a thumbnail only for an image they
// can read, a thumbnail an admin already cached is not served to someone who
// cannot read its source, and an unknown serial does not fall back to the
// internal drive for them.
func TestThumbnailAccess(t *testing.T) {
	h := newThumbnailHarness(t)
	writeJPEG(t, h.filesDir, "shared/a.jpg")
	writeJPEG(t, h.filesDir, "private/b.jpg")

	// The admin warms the cache for both and writes no rows doing so.
	for _, p := range []string{"/api/v0/thumbnails/shared/a.jpg", "/api/v0/thumbnails/private/b.jpg"} {
		if code := h.get(p); code != http.StatusOK {
			t.Fatalf("admin GET %s = %d, want 200", p, code)
		}
	}
	var rows int
	if err := h.database.Db.QueryRow(`SELECT COUNT(*) FROM path_access`).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != 0 {
		t.Errorf("admin thumbnails wrote %d access rows, want 0", rows)
	}

	h.asUser()
	if code := h.get("/api/v0/thumbnails/shared/a.jpg"); code != http.StatusNotFound {
		t.Errorf("cached thumbnail with no rows = %d, want 404", code)
	}
	h.grantRead(t, "shared")
	for path, want := range map[string]int{
		"/api/v0/thumbnails/shared/a.jpg":             http.StatusOK,
		"/api/v0/thumbnails/private/b.jpg":            http.StatusNotFound,
		"/api/v0/thumbnails/shared/a.jpg?serial=nope": http.StatusNotFound,
	} {
		if code := h.get(path); code != want {
			t.Errorf("user GET %s = %d, want %d", path, code, want)
		}
	}

	h.asAdmin()
	if code := h.get("/api/v0/thumbnails/private/b.jpg"); code != http.StatusOK {
		t.Errorf("admin GET private/b.jpg after the user = %d, want 200", code)
	}
}

// TestThumbnailAccess_ArchiveEntry checks a thumbnail of an entry inside an
// archive is checked against the archive: the check runs before the archive
// branch, so a non-admin gets 404 until the archive is shared with them.
func TestThumbnailAccess_ArchiveEntry(t *testing.T) {
	h := newThumbnailHarness(t)
	writeZipWithPNG(t, h.filesDir)
	const entry = "/api/v0/thumbnails/photos.zip/pics/red.png"

	if code := h.get(entry); code != http.StatusOK {
		t.Fatalf("admin GET %s = %d, want 200", entry, code)
	}
	h.asUser()
	if code := h.get(entry); code != http.StatusNotFound {
		t.Errorf("user GET archive entry with no rows = %d, want 404", code)
	}
	h.grantRead(t, "photos.zip")
	if code := h.get(entry); code != http.StatusOK {
		t.Errorf("user GET archive entry with the archive shared = %d, want 200", code)
	}
}

// TestThumbnail_TrashedImage checks the Trash page's thumbnails, which ask for
// the trashed item's TrashPath, still come from wherever the trash sits on
// disk (#2173), read through the namespace's trash path (#2645).
func TestThumbnail_TrashedImage(t *testing.T) {
	h := newThumbnailHarness(t)
	writeJPEG(t, h.filesDir, "a.jpg")
	p := "/api/v0/thumbnails/" + storageutil.TrashPath(h.trash(t, "a.jpg"), "")
	if code := h.get(p); code != http.StatusOK {
		t.Errorf("GET %s = %d, want 200", p, code)
	}
}

// TestThumbnailAccess_TrashedImage checks non-admin trash thumbnails follow
// CanSeeTrash (with no per-file path_access row on .trash/<name>), hide
// other accounts' trashed photos, and keep locked private trashed photos 404.
func TestThumbnailAccess_TrashedImage(t *testing.T) {
	h := newThumbnailHarness(t)
	eveID := h.createUser(t, "eve")
	carolID := h.createUser(t, "carol")

	writeJPEG(t, h.filesDir, "bob/mine.jpg")
	writeJPEG(t, h.filesDir, "bob/album/nested.jpg")
	writeJPEG(t, h.filesDir, "bob/secret.jpg")
	writeJPEG(t, h.filesDir, "shared/pic.jpg")

	if err := h.database.Queries.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: carolID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}

	mineTrash := h.trashWith(t, "bob/mine.jpg", vfs.TrashOptions{TrashedBy: h.userID})
	albumTrash := h.trashWith(t, "bob/album", vfs.TrashOptions{TrashedBy: h.userID})
	secretTrash := h.trashWith(t, "bob/secret.jpg", vfs.TrashOptions{TrashedBy: h.userID})
	sharedTrash := h.trashWith(t, "shared/pic.jpg", vfs.TrashOptions{TrashedBy: h.userID})

	if err := h.database.Queries.MarkPhotoVisibility(context.Background(), db.MarkPhotoVisibilityParams{
		UserID:  h.userID,
		RelPath: storageutil.TrashPath(secretTrash, ""),
		State:   visibilityutil.StatePrivate,
	}); err != nil {
		t.Fatal(err)
	}

	mineURL := "/api/v0/thumbnails/" + storageutil.TrashPath(mineTrash, "")
	nestedURL := "/api/v0/thumbnails/" + storageutil.TrashPath(albumTrash, "nested.jpg")
	secretURL := "/api/v0/thumbnails/" + storageutil.TrashPath(secretTrash, "")
	sharedURL := "/api/v0/thumbnails/" + storageutil.TrashPath(sharedTrash, "")

	h.asUser()
	for path, want := range map[string]int{
		mineURL:   http.StatusOK,
		nestedURL: http.StatusOK,
		sharedURL: http.StatusOK,
		secretURL: http.StatusNotFound,
	} {
		if code := h.get(path); code != want {
			t.Errorf("bob locked GET %s = %d, want %d", path, code, want)
		}
	}

	*h.privateUnlocked = true
	if code := h.get(secretURL); code != http.StatusOK {
		t.Errorf("bob unlocked GET %s = %d, want 200", secretURL, code)
	}
	*h.privateUnlocked = false

	h.asUserID(carolID)
	if code := h.get(sharedURL); code != http.StatusOK {
		t.Errorf("carol GET shared trash %s = %d, want 200", sharedURL, code)
	}
	if code := h.get(mineURL); code != http.StatusNotFound {
		t.Errorf("carol GET bob trash %s = %d, want 404", mineURL, code)
	}

	h.asUserID(eveID)
	for _, path := range []string{mineURL, nestedURL, sharedURL, secretURL} {
		if code := h.get(path); code != http.StatusNotFound {
			t.Errorf("eve GET %s = %d, want 404", path, code)
		}
	}
}

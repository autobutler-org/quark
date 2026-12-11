package photos_test

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/gin-gonic/gin"
)

// newMapPackEngine mounts both photo routers the way routes.go does, the
// admin one behind the admin check, with a job queue running the install job
// and the map packs coming from a fake catalog serving one pack, "home".
func newMapPackEngine(t *testing.T, username *string) (*gin.Engine, *jobutil.Queue) {
	t.Helper()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	testkit.CreateUser(t, database, "admin")
	testkit.CreateUser(t, database, "member")
	if _, err := database.Queries.PromoteToAdmin(ctx, "admin"); err != nil {
		t.Fatal(err)
	}

	var archive bytes.Buffer
	w := tar.NewWriter(&archive)
	if err := w.WriteHeader(&tar.Header{Name: "0/0/0.png", Mode: 0o644, Size: 4, Typeflag: tar.TypeReg}); err != nil {
		t.Fatal(err)
	}
	_, _ = w.Write([]byte("tile"))
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(archive.Bytes())
	catalog, _ := json.Marshal(map[string]any{"packs": []map[string]any{{
		"id": "home", "name": "Home region", "version": "1", "url": "home.tar",
		"bytes": archive.Len(), "sha256": hex.EncodeToString(digest[:]), "maxZoom": 0,
	}}})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog.json":
			_, _ = w.Write(catalog)
		case "/home.tar":
			_, _ = w.Write(archive.Bytes())
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)
	source := &photos.MapPackSource{
		CatalogURL: server.URL + "/catalog.json",
		Client:     server.Client(),
		TilesDir:   filepath.Join(t.TempDir(), "maps", "tiles"),
	}

	bus := eventbus.New()
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: bus})
	queue.Register(jobutil.RegisterParams{
		Kind:    photos.MapPackKind,
		Handler: source.InstallHandler(bus),
	})
	runCtx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		queue.Run(runCtx)
	}()
	t.Cleanup(func() { cancel(); <-done })

	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal {
			return accessutil.Principal{IsAdmin: *username == "admin", UserID: 1}
		}),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", *username)
			c.Next()
		}),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database: database, EventBus: bus, JobQueue: queue, MapPacks: source,
		})),
		testkit.WithAdminRouter(database, photos.NewAdminRouter(photos.AdminDeps{
			EventBus: bus, JobQueue: queue, MapPacks: source,
		})),
	)
	return engine, queue
}

func doMapPackReq(engine *gin.Engine, method, path, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	engine.ServeHTTP(w, req)
	return w
}

// An admin lists the catalog, installs a pack as a job, after which the map
// tile route serves it and everyone sees it installed, then removes it. A
// member may read the status but not list, install or remove (#4278).
func TestMapPack_InstallAndRemove(t *testing.T) {
	username := "member"
	engine, queue := newMapPackEngine(t, &username)

	for _, r := range []struct{ method, path, body string }{
		{http.MethodGet, "/api/v0/photos/map-packs", ""},
		{http.MethodPost, "/api/v0/photos/map-pack", `{"packId":"home"}`},
		{http.MethodDelete, "/api/v0/photos/map-pack", ""},
	} {
		if w := doMapPackReq(engine, r.method, r.path, r.body); w.Code != http.StatusForbidden {
			t.Fatalf("member %s %s = %d, want 403", r.method, r.path, w.Code)
		}
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-pack", ""); w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"installed":null`) {
		t.Fatalf("member status = %d %s", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-tiles/0/0/0", ""); w.Code != http.StatusNotFound {
		t.Fatalf("tile before install = %d", w.Code)
	}

	username = "admin"
	w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-packs", "")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"id":"home"`) {
		t.Fatalf("list = %d %s", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodPost, "/api/v0/photos/map-pack", `{"packId":"elsewhere"}`); w.Code != http.StatusNotFound {
		t.Fatalf("unknown pack = %d", w.Code)
	}
	if w := doMapPackReq(engine, http.MethodPost, "/api/v0/photos/map-pack", `{}`); w.Code != http.StatusBadRequest {
		t.Fatalf("no pack = %d", w.Code)
	}
	w = doMapPackReq(engine, http.MethodPost, "/api/v0/photos/map-pack", `{"packId":"home"}`)
	if w.Code != http.StatusAccepted {
		t.Fatalf("install = %d %s", w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &queued)
	deadline := time.Now().Add(20 * time.Second)
	for {
		got, err := queue.Get(context.Background(), jobutil.GetParams{ID: queued.JobID})
		if err != nil {
			t.Fatal(err)
		}
		if got.Job.Status == jobutil.StatusCompleted {
			break
		}
		if got.Job.Status == jobutil.StatusFailed || time.Now().After(deadline) {
			t.Fatalf("job = %+v", got.Job)
		}
		time.Sleep(20 * time.Millisecond)
	}

	username = "member"
	if w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-tiles/0/0/0", ""); w.Code != http.StatusOK || w.Body.String() != "tile" {
		t.Fatalf("tile after install = %d %q", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-pack", ""); !strings.Contains(w.Body.String(), `"id":"home"`) {
		t.Fatalf("status after install = %s", w.Body.String())
	}

	username = "admin"
	if w := doMapPackReq(engine, http.MethodDelete, "/api/v0/photos/map-pack", ""); w.Code != http.StatusOK {
		t.Fatalf("remove = %d", w.Code)
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v0/photos/map-pack", ""); !strings.Contains(w.Body.String(), `"installed":null`) {
		t.Fatalf("status after remove = %s", w.Body.String())
	}
}

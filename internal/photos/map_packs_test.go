package photos_test

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
)

// tarOf builds a tar holding each name with its content, in order.
func tarOf(t *testing.T, entries ...[2]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	w := tar.NewWriter(&buf)
	for _, e := range entries {
		if err := w.WriteHeader(&tar.Header{Name: e[0], Mode: 0o644, Size: int64(len(e[1])), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(e[1])); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func sum(b []byte) string {
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:])
}

// fakeMapSource serves catalog.json listing packs and each pack's archive under
// /packs/<id>.tar, and returns a Source pointed at it and a temp directory.
type fakeMapSource struct {
	*photos.MapPackSource
	archives map[string][]byte
	catalog  []map[string]any
	requests int
}

func newFakeMapSource(t *testing.T) *fakeMapSource {
	t.Helper()
	f := &fakeMapSource{archives: map[string][]byte{}}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.requests++
		if r.URL.Path == "/maps/catalog.json" {
			_ = json.NewEncoder(w).Encode(map[string]any{"packs": f.catalog})
			return
		}
		id := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/maps/packs/"), ".tar")
		archive, ok := f.archives[id]
		if !ok {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write(archive)
	}))
	t.Cleanup(server.Close)
	f.MapPackSource = &photos.MapPackSource{
		CatalogURL: server.URL + "/maps/catalog.json",
		Client:     server.Client(),
		TilesDir:   filepath.Join(t.TempDir(), "maps", "tiles"),
	}
	return f
}

// add lists a pack whose archive is archive, described truthfully.
func (f *fakeMapSource) add(id, version string, archive []byte) map[string]any {
	f.archives[id] = archive
	entry := map[string]any{
		"id": id, "name": "Region " + id, "description": "streets", "version": version,
		"url": "packs/" + id + ".tar", "bytes": len(archive), "sha256": sum(archive), "maxZoom": 2,
	}
	f.catalog = append(f.catalog, entry)
	return entry
}

func (f *fakeMapSource) pack(t *testing.T, id string) photos.MapPack {
	t.Helper()
	packs, err := f.Catalog(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range packs {
		if p.ID == id {
			return p
		}
	}
	t.Fatalf("catalog has no %s", id)
	return photos.MapPack{}
}

func (f *fakeMapSource) install(t *testing.T, bus *eventbus.Bus, pack photos.MapPack) ([]float64, error) {
	t.Helper()
	raw, err := json.Marshal(map[string]any{"pack": pack})
	if err != nil {
		t.Fatal(err)
	}
	var progress []float64
	handler := f.InstallHandler(bus)
	err = handler.Run(context.Background(), raw, func(p float64) { progress = append(progress, p) })
	return progress, err
}

func (f *fakeMapSource) tile(t *testing.T, z, x, y string) string {
	t.Helper()
	tile, err := photos.OpenMapTile(photos.OpenMapTileParams{Dir: f.TilesDir, Z: z, X: x, Y: y})
	if err != nil {
		return ""
	}
	defer tile.Reader.Close()
	var buf bytes.Buffer
	if _, err := buf.ReadFrom(tile.Reader); err != nil {
		t.Fatal(err)
	}
	return buf.String()
}

// The catalog keeps only usable entries and resolves each url against its
// own, so a pack can sit beside the catalog.
func TestMapPackCatalog_KeepsUsablePacks(t *testing.T) {
	f := newFakeMapSource(t)
	f.add("europe", "1", tarOf(t, [2]string{"0/0/0.png", "tile"}))
	bad := []map[string]any{
		{"id": "Upper", "name": "x", "url": "a.tar", "bytes": 1, "sha256": strings.Repeat("a", 64)},
		{"id": "no-sum", "name": "x", "url": "a.tar", "bytes": 1, "sha256": "abc"},
		{"id": "no-size", "name": "x", "url": "a.tar", "bytes": 0, "sha256": strings.Repeat("a", 64)},
		{"id": "no-name", "name": " ", "url": "a.tar", "bytes": 1, "sha256": strings.Repeat("a", 64)},
		{"id": "file", "name": "x", "url": "file:///etc/passwd", "bytes": 1, "sha256": strings.Repeat("a", 64)},
		{"id": "deep", "name": "x", "url": "a.tar", "bytes": 1, "sha256": strings.Repeat("a", 64), "maxZoom": 20},
	}
	f.catalog = append(f.catalog, bad...)
	packs, err := f.Catalog(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(packs) != 1 || packs[0].ID != "europe" {
		t.Fatalf("packs = %+v, want only europe", packs)
	}
	if want := strings.TrimSuffix(f.CatalogURL, "catalog.json") + "packs/europe.tar"; packs[0].URL != want {
		t.Fatalf("url = %s, want %s", packs[0].URL, want)
	}
}

func TestMapPackCatalog_Unavailable(t *testing.T) {
	f := newFakeMapSource(t)
	f.CatalogURL = strings.Replace(f.CatalogURL, "catalog.json", "missing.json", 1)
	_, err := f.Catalog(context.Background())
	if !errors.Is(err, photos.ErrMapCatalogUnavailable) {
		t.Fatalf("err = %v, want ErrCatalogUnavailable", err)
	}
}

// Installing writes every tile, records the pack, reports progress up to 1
// and announces the change; anything in the archive that is not a tile in
// range, a path out of the pack among them, is never written.
func TestMapPackInstall_WritesTilesAndRecord(t *testing.T) {
	f := newFakeMapSource(t)
	f.add("europe", "2026-12", tarOf(t,
		[2]string{"0/0/0.png", "z0"},
		[2]string{"./1/1/0.png", "z1"},
		[2]string{"../escape.png", "no"},
		[2]string{"1/0/../../../escape.png", "no"},
		[2]string{"1/2/0.png", "out of range"},
		[2]string{"README.txt", "no"},
		[2]string{"pack.json", `{"id":"forged"}`},
	))
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()

	progress, err := f.install(t, bus, f.pack(t, "europe"))
	if err != nil {
		t.Fatal(err)
	}
	if got := f.tile(t, "0", "0", "0"); got != "z0" {
		t.Fatalf("tile 0/0/0 = %q", got)
	}
	if got := f.tile(t, "1", "1", "0"); got != "z1" {
		t.Fatalf("tile 1/1/0 = %q", got)
	}
	root := filepath.Dir(f.TilesDir)
	for _, p := range []string{filepath.Join(filepath.Dir(root), "escape.png"), filepath.Join(root, "escape.png"), filepath.Join(f.TilesDir, "README.txt")} {
		if _, err := os.Stat(p); err == nil {
			t.Fatalf("%s was written", p)
		}
	}
	entries, _ := os.ReadDir(root)
	if len(entries) != 1 {
		t.Fatalf("map directory holds %d entries, want only tiles", len(entries))
	}
	if last := progress[len(progress)-1]; last != 1 {
		t.Fatalf("last progress = %v", last)
	}
	status, err := f.Status()
	if err != nil {
		t.Fatal(err)
	}
	got := status.Installed
	if got == nil || got.ID != "europe" || got.Version != "2026-12" || got.Tiles != 2 || got.InstalledAt.IsZero() {
		t.Fatalf("installed = %+v", got)
	}
	select {
	case e := <-events:
		if e.Kind != eventbus.EventMapPackChanged {
			t.Fatalf("event = %s", e.Kind)
		}
	default:
		t.Fatal("no map_pack_changed event")
	}
}

// A download that does not match the catalog, or one that fails midway,
// leaves the pack already installed alone and nothing staged beside it.
func TestMapPackInstall_BadDownloadKeepsOldPack(t *testing.T) {
	f := newFakeMapSource(t)
	f.add("old", "1", tarOf(t, [2]string{"0/0/0.png", "old"}))
	if _, err := f.install(t, nil, f.pack(t, "old")); err != nil {
		t.Fatal(err)
	}
	good := tarOf(t, [2]string{"0/0/0.png", "new"})
	f.add("new", "2", good)
	pack := f.pack(t, "new")

	tampered := pack
	tampered.SHA256 = strings.Repeat("0", 64)
	short := pack
	short.Bytes = pack.Bytes + 10
	long := pack
	long.Bytes = pack.Bytes - 10
	missing := pack
	missing.URL = strings.Replace(pack.URL, "new.tar", "gone.tar", 1)
	for name, p := range map[string]photos.MapPack{"checksum": tampered, "short": short, "long": long, "missing": missing} {
		_, err := f.install(t, nil, p)
		if err == nil {
			t.Fatalf("%s: installed", name)
		}
		if name != "missing" && !errors.Is(err, photos.ErrBadMapPack) {
			t.Fatalf("%s: err = %v, want ErrBadPack", name, err)
		}
		if got := f.tile(t, "0", "0", "0"); got != "old" {
			t.Fatalf("%s: tile = %q, want the old pack's", name, got)
		}
		if entries, _ := os.ReadDir(filepath.Dir(f.TilesDir)); len(entries) != 1 {
			t.Fatalf("%s: %d entries left beside the pack", name, len(entries))
		}
	}

	f.archives["empty"] = tarOf(t, [2]string{"notes.txt", "x"})
	empty := pack
	empty.URL = strings.Replace(pack.URL, "new.tar", "empty.tar", 1)
	empty.Bytes = int64(len(f.archives["empty"]))
	empty.SHA256 = sum(f.archives["empty"])
	if _, err := f.install(t, nil, empty); !errors.Is(err, photos.ErrBadMapPack) {
		t.Fatalf("empty pack: err = %v, want ErrBadPack", err)
	}

	// The update itself replaces the old pack whole.
	if _, err := f.install(t, nil, pack); err != nil {
		t.Fatal(err)
	}
	if got := f.tile(t, "0", "0", "0"); got != "new" {
		t.Fatalf("after update tile = %q", got)
	}
}

// A pack is refused before anything is downloaded when the disk cannot hold
// it.
func TestMapPackInstall_NoSpace(t *testing.T) {
	f := newFakeMapSource(t)
	f.add("huge", "1", tarOf(t, [2]string{"0/0/0.png", "x"}))
	pack := f.pack(t, "huge")
	pack.Bytes = 1 << 62
	before := f.requests
	if _, err := f.install(t, nil, pack); !errors.Is(err, photos.ErrNoSpaceForMapPack) {
		t.Fatalf("err = %v, want ErrNoSpace", err)
	}
	if f.requests != before {
		t.Fatal("the pack was requested anyway")
	}
}

// Removing deletes the pack and announces it; removing again changes nothing.
func TestMapPackRemove(t *testing.T) {
	f := newFakeMapSource(t)
	f.add("europe", "1", tarOf(t, [2]string{"0/0/0.png", "z0"}))
	if _, err := f.install(t, nil, f.pack(t, "europe")); err != nil {
		t.Fatal(err)
	}
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	for i := range 2 {
		if err := f.Remove(bus); err != nil {
			t.Fatal(err)
		}
		status, err := f.Status()
		if err != nil || status.Installed != nil {
			t.Fatalf("after remove %d: %+v, %v", i, status.Installed, err)
		}
	}
	if entries, _ := os.ReadDir(filepath.Dir(f.TilesDir)); len(entries) != 0 {
		t.Fatalf("%d entries left", len(entries))
	}
	if n := len(events); n != 1 {
		t.Fatalf("%d events, want one", n)
	}
}

// A tile tree put there by hand counts as installed, with no name.
func TestMapPackStatus_HandMadeTree(t *testing.T) {
	f := newFakeMapSource(t)
	status, err := f.Status()
	if err != nil || status.Installed != nil {
		t.Fatalf("no tree: %+v, %v", status.Installed, err)
	}
	if err := os.MkdirAll(filepath.Join(f.TilesDir, "0", "0"), 0o755); err != nil {
		t.Fatal(err)
	}
	status, err = f.Status()
	if err != nil || status.Installed == nil || status.Installed.ID != "" {
		t.Fatalf("hand-made tree: %+v, %v", status.Installed, err)
	}
}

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
	t.Parallel()
	username := "member"
	engine, queue := newMapPackEngine(t, &username)

	for _, r := range []struct{ method, path, body string }{
		{http.MethodGet, "/api/v1/photos/map-packs", ""},
		{http.MethodPost, "/api/v1/photos/map-pack", `{"packId":"home"}`},
		{http.MethodDelete, "/api/v1/photos/map-pack", ""},
	} {
		if w := doMapPackReq(engine, r.method, r.path, r.body); w.Code != http.StatusForbidden {
			t.Fatalf("member %s %s = %d, want 403", r.method, r.path, w.Code)
		}
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-pack", ""); w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"installed":null`) {
		t.Fatalf("member status = %d %s", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-tiles/0/0/0", ""); w.Code != http.StatusNotFound {
		t.Fatalf("tile before install = %d", w.Code)
	}

	username = "admin"
	w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-packs", "")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"id":"home"`) {
		t.Fatalf("list = %d %s", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodPost, "/api/v1/photos/map-pack", `{"packId":"elsewhere"}`); w.Code != http.StatusNotFound {
		t.Fatalf("unknown pack = %d", w.Code)
	}
	if w := doMapPackReq(engine, http.MethodPost, "/api/v1/photos/map-pack", `{}`); w.Code != http.StatusBadRequest {
		t.Fatalf("no pack = %d", w.Code)
	}
	w = doMapPackReq(engine, http.MethodPost, "/api/v1/photos/map-pack", `{"packId":"home"}`)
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
	if w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-tiles/0/0/0", ""); w.Code != http.StatusOK || w.Body.String() != "tile" {
		t.Fatalf("tile after install = %d %q", w.Code, w.Body.String())
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-pack", ""); !strings.Contains(w.Body.String(), `"id":"home"`) {
		t.Fatalf("status after install = %s", w.Body.String())
	}

	username = "admin"
	if w := doMapPackReq(engine, http.MethodDelete, "/api/v1/photos/map-pack", ""); w.Code != http.StatusOK {
		t.Fatalf("remove = %d", w.Code)
	}
	if w := doMapPackReq(engine, http.MethodGet, "/api/v1/photos/map-pack", ""); !strings.Contains(w.Body.String(), `"installed":null`) {
		t.Fatalf("status after remove = %s", w.Body.String())
	}
}

// TestOpenMapTile opens a tile inside the pack and refuses every z/x/y that
// is not a plain in-range tile number, so no request names a file outside it.
func TestOpenMapTile(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "0", "0"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "0", "0", "0.png"), []byte("tile"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "secret.png"), []byte("no"), 0o644); err != nil {
		t.Fatal(err)
	}
	got, err := photos.OpenMapTile(photos.OpenMapTileParams{Dir: dir, Z: "0", X: "0", Y: "0"})
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(got.Reader)
	_ = got.Reader.Close()
	if string(body) != "tile" || got.Size != 4 {
		t.Errorf("tile = %q (%d bytes)", body, got.Size)
	}
	for _, tc := range [][3]string{
		{"0", "0", "1"}, {"0", "1", "0"}, {"1", "0", "0"}, {"20", "0", "0"},
		{"-1", "0", "0"}, {"0", "..", "secret"}, {"0x0", "0", "0"}, {"", "0", "0"},
	} {
		_, err := photos.OpenMapTile(photos.OpenMapTileParams{Dir: dir, Z: tc[0], X: tc[1], Y: tc[2]})
		if !errors.Is(err, photos.ErrNoMapTile) {
			t.Errorf("%v: err = %v, want ErrNoMapTile", tc, err)
		}
	}
}

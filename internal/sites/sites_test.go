package sites_test

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/sites"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

const blog = "users/bob/My Blog"

// harness is the sites API and the public site routes over one real device.
// An API request acts as the account its ?as= names.
type harness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	bob      int64
	files    string
}

func newHarness(t *testing.T) harness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	bob := testkit.CreateUser(t, database, "bob").ID
	carol := testkit.CreateUser(t, database, "carol").ID
	dave := testkit.CreateUser(t, database, "dave").ID
	testkit.GrantPathAccess(t, database, bob, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, carol, blog, accessutil.Write)
	principals := map[string]accessutil.Principal{
		"bob": {UserID: bob}, "carol": {UserID: carol}, "dave": {UserID: dave}, "admin": {UserID: 99, IsAdmin: true},
	}
	deps := sites.Deps{Database: database, Storage: store.Service, VFSRegistry: store.Registry}
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "principal", principals[c.Query("as")])
			c.Next()
		}),
		testkit.WithRouter(sites.NewRouter(deps)),
	)
	sites.Register(engine, deps)
	h := harness{engine: engine, database: database, bob: bob, files: store.FilesPath}
	h.write(t, blog+"/index.html", "<h1>hi</h1>")
	h.write(t, blog+"/css/site.css", "body{}")
	return h
}

func (h harness) write(t *testing.T, rel, body string) {
	t.Helper()
	p := filepath.Join(h.files, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func (h harness) do(method, target, body string, header ...string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, strings.NewReader(body))
	for i := 0; i+1 < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}
	rec := httptest.NewRecorder()
	h.engine.ServeHTTP(rec, req)
	return rec
}

func (h harness) change(t *testing.T, method, as, rel string) (int, string) {
	t.Helper()
	body, err := json.Marshal(map[string]string{"relPath": rel})
	if err != nil {
		t.Fatal(err)
	}
	rec := h.do(method, "/api/v0/sites?as="+as, string(body))
	var got struct {
		Path string `json:"path"`
	}
	if rec.Code == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
	}
	return rec.Code, got.Path
}

func (h harness) publish(t *testing.T, rel string) string {
	t.Helper()
	code, site := h.change(t, http.MethodPut, "bob", rel)
	if code != http.StatusOK || site == "" {
		t.Fatalf("publish %q = %d %q", rel, code, site)
	}
	return site
}

func (h harness) wantCode(t *testing.T, target string, want int) *httptest.ResponseRecorder {
	t.Helper()
	rec := h.do(http.MethodGet, target, "")
	if rec.Code != want {
		t.Errorf("GET %s = %d, want %d: %.80s", target, rec.Code, want, rec.Body)
	}
	return rec
}

func TestPublishServesTheFolderUntilUnpublished(t *testing.T) {
	h := newHarness(t)
	h.wantCode(t, "/sites/my-blog/", http.StatusNotFound)

	site := h.publish(t, blog)
	if site != "/sites/my-blog/" {
		t.Fatalf("site = %q", site)
	}
	if again := h.publish(t, blog); again != site {
		t.Errorf("publishing twice = %q, want %q", again, site)
	}
	rec := h.do(http.MethodGet, "/api/v0/sites?as=bob&relPath=users/bob/My%20Blog", "")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), site) {
		t.Errorf("status = %d %s", rec.Code, rec.Body)
	}

	rec = h.wantCode(t, site, http.StatusOK)
	if rec.Body.String() != "<h1>hi</h1>" {
		t.Errorf("index = %q", rec.Body)
	}
	if csp := rec.Header().Get("Content-Security-Policy"); !strings.HasPrefix(csp, "sandbox ") || strings.Contains(csp, "allow-same-origin") {
		t.Errorf("Content-Security-Policy = %q, want a sandbox with its own origin", csp)
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-cache" {
		t.Errorf("Cache-Control = %q", cc)
	}
	rec = h.wantCode(t, site+"css/site.css", http.StatusOK)
	if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/css") {
		t.Errorf("css Content-Type = %q", ct)
	}
	h.wantCode(t, "/sites/my-blog", http.StatusMovedPermanently)
	h.wantCode(t, site+"missing.html", http.StatusNotFound)

	rec = h.do(http.MethodGet, site+"css/site.css", "", "Range", "bytes=0-3")
	if rec.Code != http.StatusPartialContent || rec.Body.String() != "body" {
		t.Errorf("range = %d %q", rec.Code, rec.Body)
	}
	if rec = h.do(http.MethodHead, site, ""); rec.Code != http.StatusOK || rec.Body.Len() != 0 {
		t.Errorf("HEAD = %d, %d bytes", rec.Code, rec.Body.Len())
	}

	if code, path := h.change(t, http.MethodDelete, "bob", blog); code != http.StatusOK || path != "" {
		t.Errorf("unpublish = %d %q", code, path)
	}
	h.wantCode(t, site, http.StatusNotFound)
}

func TestOnlyAnOwnerPublishes(t *testing.T) {
	h := newHarness(t)
	for as, want := range map[string]int{"carol": http.StatusForbidden, "dave": http.StatusNotFound} {
		for _, method := range []string{http.MethodPut, http.MethodDelete} {
			if code, _ := h.change(t, method, as, blog); code != want {
				t.Errorf("%s as %s = %d, want %d", method, as, code, want)
			}
		}
		if rec := h.do(http.MethodGet, "/api/v0/sites?as="+as+"&relPath=users/bob/My%20Blog", ""); rec.Code != want {
			t.Errorf("GET as %s = %d, want %d", as, rec.Code, want)
		}
	}
}

func TestPublishRefusesWhatIsNotAnOrdinaryFolder(t *testing.T) {
	h := newHarness(t)
	h.write(t, "groups/family/a.txt", "a")
	for rel, want := range map[string]int{
		"":                       http.StatusBadRequest,
		"users":                  http.StatusBadRequest,
		"users/bob":              http.StatusBadRequest,
		"groups/family":          http.StatusBadRequest,
		".trash/x":               http.StatusBadRequest,
		blog + "/index.html":     http.StatusBadRequest,
		"users/bob/nothing-here": http.StatusNotFound,
	} {
		if code, _ := h.change(t, http.MethodPut, "admin", rel); code != want {
			t.Errorf("publish %q = %d, want %d", rel, code, want)
		}
	}
}

func TestSlugsAreSafeAndUnique(t *testing.T) {
	h := newHarness(t)
	h.write(t, "users/bob/old/my_blog/a.txt", "old")
	h.write(t, "users/bob/日本/a.txt", "jp")
	h.publish(t, blog)
	if got := h.publish(t, "users/bob/old/my_blog"); got != "/sites/my-blog-2/" {
		t.Errorf("second slug = %q", got)
	}
	if got := h.publish(t, "users/bob/日本"); got != "/sites/site/" {
		t.Errorf("slug with no usable letters = %q", got)
	}
}

func TestSiteHidesWhatIsNotItsOwn(t *testing.T) {
	h := newHarness(t)
	h.write(t, "users/bob/secret.txt", "secret")
	h.write(t, blog+"/pics/.env", "TOKEN=1")
	h.write(t, blog+"/pics/private.txt", "private")
	h.write(t, blog+"/pics/cat.txt", "cat")
	h.write(t, blog+"/.git/config", "git")
	for link, dest := range map[string]string{"leak.txt": "secret.txt", "alias.txt": "My Blog/pics/cat.txt"} {
		if err := os.Symlink(filepath.Join(h.files, "users/bob", dest), filepath.Join(h.files, blog, "pics", link)); err != nil {
			t.Fatal(err)
		}
	}
	if err := h.database.Queries.MarkPhotoVisibility(context.Background(), db.MarkPhotoVisibilityParams{
		UserID: h.bob, RelPath: blog + "/pics/private.txt", State: "private",
	}); err != nil {
		t.Fatal(err)
	}
	site := h.publish(t, blog)

	for _, p := range []string{"pics/.env", ".git/config", ".git/", "pics/private.txt", "pics/leak.txt", "..%2F" + "secret.txt", "%2e%2e/secret.txt"} {
		if rec := h.do(http.MethodGet, site+p, ""); rec.Code == http.StatusOK {
			t.Errorf("GET %s = 200 %q, want it refused", p, rec.Body)
		}
	}
	h.wantCode(t, site+"pics/alias.txt", http.StatusOK)

	listing := h.wantCode(t, site+"pics/", http.StatusOK).Body.String()
	if !strings.Contains(listing, "cat.txt") || !strings.Contains(listing, "alias.txt") {
		t.Errorf("listing leaves out a servable file: %s", listing)
	}
	for _, name := range []string{".env", "private.txt", "leak.txt"} {
		if strings.Contains(listing, name) {
			t.Errorf("listing names %s: %s", name, listing)
		}
	}
}

// Browsers refuse to open a PDF in a sandbox, so PDFs go without one. Nothing
// but a PDF may.
func TestOnlyPDFsSkipTheSandbox(t *testing.T) {
	h := newHarness(t)
	h.write(t, blog+"/cv.PDF", "<script>alert(1)</script>")
	h.write(t, blog+"/trap.pdf/index.html", "<h1>trap</h1>")
	site := h.publish(t, blog)

	header := h.wantCode(t, site+"cv.PDF", http.StatusOK).Header()
	if header.Get("Content-Security-Policy") != "" || header.Get("Content-Type") != "application/pdf" || header.Get("X-Content-Type-Options") != "nosniff" {
		t.Errorf("PDF headers = %v", header)
	}
	if csp := h.wantCode(t, site+"trap.pdf/", http.StatusOK).Header().Get("Content-Security-Policy"); csp == "" {
		t.Error("a page in a folder named like a PDF is served without the sandbox")
	}
}

func TestSiteFollowsItsFolder(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	site := h.publish(t, blog)
	move := func(from, to string) {
		t.Helper()
		if _, err := accessutil.MoveRows(accessutil.MoveRowsParams{Ctx: ctx, Database: h.database, OldPath: from, NewPath: to}); err != nil {
			t.Fatal(err)
		}
	}

	if err := os.Rename(filepath.Join(h.files, blog), filepath.Join(h.files, "users/bob/journal")); err != nil {
		t.Fatal(err)
	}
	move(blog, "users/bob/journal")
	h.wantCode(t, site, http.StatusOK)

	move("users/bob/journal", ".trash/journal")
	h.wantCode(t, site, http.StatusNotFound)
	move(".trash/journal", "users/bob/journal")

	if _, err := accessutil.DeleteRows(accessutil.DeleteRowsParams{Ctx: ctx, Database: h.database, Paths: []string{"users/bob/journal"}}); err != nil {
		t.Fatal(err)
	}
	h.wantCode(t, site, http.StatusNotFound)
}

// A photo on a site leaves the Quark, so its location goes the way a shared
// download's does (#4177).
func TestSitePhotosLoseTheirLocation(t *testing.T) {
	h := newHarness(t)
	photo, err := os.ReadFile(filepath.Join("..", "files", "testdata", "gps.jpg"))
	if err != nil {
		t.Fatal(err)
	}
	h.write(t, blog+"/cat.jpg", string(photo))
	site := h.publish(t, blog)
	rec := h.wantCode(t, site+"cat.jpg", http.StatusOK)
	got, err := io.ReadAll(rec.Body)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != len(photo) || string(got) == string(photo) {
		t.Errorf("photo was served with its metadata: %d bytes, want %d with the location blanked", len(got), len(photo))
	}
}

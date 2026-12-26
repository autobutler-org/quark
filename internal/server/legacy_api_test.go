package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// newLegacyTestHandler is every router on a Quark without a database, plus one
// route registered after the cutover, behind the /api/v0 dispatch.
func newLegacyTestHandler(t *testing.T) (*gin.Engine, http.Handler) {
	t.Helper()
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	setupRouters(engine, nil, NewDeps(), serverutil.NewRoutePolicies())
	echo := func(c *gin.Context) {
		c.String(http.StatusOK, "%s %s", c.Request.URL.RequestURI(), c.Param("id"))
	}
	engine.GET(apiPrefix+"/v1-only/:id", echo)
	engine.POST(apiPrefix+"/files", echo)
	return engine, legacyAPI(engine)
}

// TestLegacyAPI_FrozenRoutesAreLive fails when a route old clients call under
// /api/v0 is gone from /api/v1.
func TestLegacyAPI_FrozenRoutesAreLive(t *testing.T) {
	engine, _ := newLegacyTestHandler(t)
	live := map[string]bool{}
	for _, route := range engine.Routes() {
		if strings.HasPrefix(route.Path, legacyAPIPrefix) {
			t.Errorf("%s %s is mounted under %s: mount it under %s", route.Method, route.Path, legacyAPIPrefix, apiPrefix)
		}
		live[route.Method+" "+route.Path] = true
	}
	if len(legacyRoutes) == 0 {
		t.Fatal("the frozen route list is empty")
	}
	for route := range legacyRoutes {
		if !live[route] {
			t.Errorf("%s is in legacy_v0_routes.txt but not mounted: installed clients still call it under %s", route, legacyAPIPrefix)
		}
	}
}

// TestLegacyAPI_StartupProbe checks a load balancer still polling /api/v0 sees
// the liveness answer while the server starts.
func TestLegacyAPI_StartupProbe(t *testing.T) {
	w := httptest.NewRecorder()
	legacyAPI(startupProbeHandler()).ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v0/health/live", nil))
	if w.Code != http.StatusOK {
		t.Errorf("startup /api/v0/health/live = %d, want 200", w.Code)
	}
}

func TestLegacyAPI_Dispatch(t *testing.T) {
	_, handler := newLegacyTestHandler(t)
	for _, tc := range []struct {
		name, method, path string
		wantCode           int
		wantBody           string
	}{
		{"frozen route", http.MethodGet, "/api/v0/health/live", http.StatusOK, "ok"},
		{"same route on v1", http.MethodGet, "/api/v1/health/live", http.StatusOK, "ok"},
		{"v1-only route on v1", http.MethodGet, "/api/v1/v1-only/7?q=1", http.StatusOK, "/api/v1/v1-only/7?q=1 7"},
		{"v1-only route on v0", http.MethodGet, "/api/v0/v1-only/7?q=1", http.StatusNotFound, "not found"},
		{"v1-only method on a frozen path", http.MethodPost, "/api/v0/files", http.StatusNotFound, "not found"},
		{"unknown route on v0", http.MethodGet, "/api/v0/no-such-route", http.StatusNotFound, ""},
		{"look-alike prefix", http.MethodGet, "/api/v01/health/live", http.StatusNotFound, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest(tc.method, tc.path, nil))
			if w.Code != tc.wantCode || !strings.Contains(w.Body.String(), tc.wantBody) {
				t.Errorf("%s %s = %d %q, want %d containing %q", tc.method, tc.path, w.Code, w.Body.String(), tc.wantCode, tc.wantBody)
			}
		})
	}
}

// TestLegacyAPI_RewritesInPlace checks the rewrite keeps the query and the
// path's escaping, and hands on the caller's own ResponseWriter, which a
// WebSocket upgrade hijacks and a stream flushes.
func TestLegacyAPI_RewritesInPlace(t *testing.T) {
	var got *http.Request
	var gotWriter http.ResponseWriter
	handler := legacyAPI(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got, gotWriter = r, w }))

	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPut, "/api/v0/thumbnails/a%2Fb.jpg?size=lg", nil)
	handler.ServeHTTP(w, req)
	if uri := got.URL.RequestURI(); uri != "/api/v1/thumbnails/a%2Fb.jpg?size=lg" {
		t.Errorf("rewritten to %q", uri)
	}
	if got.URL.Path != "/api/v1/thumbnails/a/b.jpg" {
		t.Errorf("path = %q", got.URL.Path)
	}
	if got.Method != http.MethodPut || gotWriter != http.ResponseWriter(w) {
		t.Error("the method or the ResponseWriter changed")
	}
	if req.URL.Path != "/api/v0/thumbnails/a/b.jpg" {
		t.Errorf("the caller's request was changed to %q", req.URL.Path)
	}

	other := httptest.NewRequest(http.MethodGet, "/photos", nil)
	handler.ServeHTTP(w, other)
	if got != other {
		t.Error("a request outside /api/v0 was not passed through as is")
	}
}

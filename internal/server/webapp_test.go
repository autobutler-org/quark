package server

// cspell:ignore notosanssc

import (
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
	"testing/fstest"

	"github.com/andybalholm/brotli"
	"github.com/gin-gonic/gin"
)

// TestServeWebApp pins how the web build goes out (#3208): compressed by
// Accept-Encoding, revalidated by ETag, and index.html for any other path.
func TestServeWebApp(t *testing.T) {
	mainJS := strings.Repeat("console.log('quark');\n", 1000)
	index := "<!doctype html><title>Quark</title>"
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.NoRoute(serveWebApp(fstest.MapFS{
		"index.html":   {Data: []byte(index)},
		"main.dart.js": {Data: []byte(mainJS)},
		"icon.png":     {Data: []byte("\x89PNG not really")},
		// Contents that sniff as plain text, so only the extension can type them.
		"canvaskit/canvaskit.wasm":       {Data: []byte("not really wasm")},
		"fonts/roboto/v32/roboto.woff2":  {Data: []byte("not really woff2")},
		"assets/fonts/MaterialIcons.otf": {Data: []byte("not really otf")},
		"assets/packages/icons.ttf":      {Data: []byte("not really ttf")},
	}))
	get := func(path string, header map[string]string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		for k, v := range header {
			req.Header.Set(k, v)
		}
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, req)
		return rec
	}
	decode := map[string]func(io.Reader) (io.Reader, error){
		"gzip": func(r io.Reader) (io.Reader, error) { return gzip.NewReader(r) },
		"br":   func(r io.Reader) (io.Reader, error) { return brotli.NewReader(r), nil },
	}

	for encoding, newReader := range decode {
		t.Run("main.dart.js as "+encoding, func(t *testing.T) {
			rec := get("/main.dart.js", map[string]string{"Accept-Encoding": encoding})
			if rec.Code != http.StatusOK {
				t.Fatalf("status %d", rec.Code)
			}
			if got := rec.Header().Get("Content-Encoding"); got != encoding {
				t.Fatalf("Content-Encoding %q, want %q", got, encoding)
			}
			if got := rec.Header().Get("Vary"); got != "Accept-Encoding" {
				t.Errorf("Vary %q", got)
			}
			if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "text/javascript") {
				t.Errorf("Content-Type %q", got)
			}
			if rec.Body.Len() >= len(mainJS)/4 {
				t.Errorf("served %d bytes of %d, not compressed", rec.Body.Len(), len(mainJS))
			}
			r, err := newReader(rec.Body)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(r)
			if err != nil || string(body) != mainJS {
				t.Fatalf("decoded body differs (err %v)", err)
			}
		})
	}

	t.Run("q=0 refuses an encoding", func(t *testing.T) {
		rec := get("/main.dart.js", map[string]string{"Accept-Encoding": "br;q=0, gzip;q=0.5"})
		if got := rec.Header().Get("Content-Encoding"); got != "gzip" {
			t.Fatalf("Content-Encoding %q, want gzip", got)
		}
	})

	t.Run("identity without Accept-Encoding", func(t *testing.T) {
		rec := get("/main.dart.js", nil)
		if rec.Header().Get("Content-Encoding") != "" || rec.Body.String() != mainJS {
			t.Fatalf("Content-Encoding %q, %d bytes", rec.Header().Get("Content-Encoding"), rec.Body.Len())
		}
	})

	t.Run("revalidates with the ETag", func(t *testing.T) {
		for _, path := range []string{"/main.dart.js", "/", "/files/photos", "/icon.png"} {
			rec := get(path, map[string]string{"Accept-Encoding": "gzip, br"})
			etag := rec.Header().Get("ETag")
			if rec.Code != http.StatusOK || etag == "" {
				t.Fatalf("%s: status %d, ETag %q", path, rec.Code, etag)
			}
			if got := rec.Header().Get("Cache-Control"); got != "no-cache" {
				t.Errorf("%s: Cache-Control %q, want no-cache", path, got)
			}
			again := get(path, map[string]string{"Accept-Encoding": "gzip, br", "If-None-Match": etag})
			if again.Code != http.StatusNotModified || again.Body.Len() != 0 {
				t.Errorf("%s: revalidation got %d with %d bytes, want 304", path, again.Code, again.Body.Len())
			}
		}
	})

	t.Run("a client route gets index.html", func(t *testing.T) {
		for _, route := range []string{"/settings/general", "/api-docs"} {
			rec := get(route, map[string]string{"Accept-Encoding": "gzip"})
			r, err := gzip.NewReader(rec.Body)
			if err != nil {
				t.Fatalf("%s: %v", route, err)
			}
			body, _ := io.ReadAll(r)
			if rec.Code != http.StatusOK || string(body) != index {
				t.Fatalf("%s: status %d, body %q", route, rec.Code, body)
			}
		}
	})

	t.Run("unknown /api/ paths return JSON 404 instead of index.html", func(t *testing.T) {
		for _, method := range []string{http.MethodGet, http.MethodPost, http.MethodDelete} {
			for _, apiPath := range []string{"/api", "/api/", "/api/unknown", "/api/v1/nonexistent"} {
				req := httptest.NewRequest(method, apiPath, nil)
				rec := httptest.NewRecorder()
				engine.ServeHTTP(rec, req)
				if rec.Code != http.StatusNotFound {
					t.Errorf("%s %s: status %d, want 404", method, apiPath, rec.Code)
				}
				if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
					t.Errorf("%s %s: Content-Type %q, want application/json", method, apiPath, ct)
				}
				if got := strings.TrimSpace(rec.Body.String()); got != `{"error":"not found"}` {
					t.Errorf("%s %s: body %q, want %q", method, apiPath, got, `{"error":"not found"}`)
				}
			}
		}
	})

	t.Run("images are not recompressed", func(t *testing.T) {
		rec := get("/icon.png", map[string]string{"Accept-Encoding": "gzip, br"})
		if got := rec.Header().Get("Content-Encoding"); got != "" {
			t.Errorf("Content-Encoding %q on a png", got)
		}
	})

	// CanvasKit and the fonts come from the Quark rather than Google (#4216),
	// so their types cannot depend on the device's /etc/mime.types.
	t.Run("renderer and fonts carry their types", func(t *testing.T) {
		for path, want := range map[string]string{
			"/canvaskit/canvaskit.wasm":       "application/wasm",
			"/fonts/roboto/v32/roboto.woff2":  "font/woff2",
			"/assets/fonts/MaterialIcons.otf": "font/otf",
			"/assets/packages/icons.ttf":      "font/ttf",
		} {
			rec := get(path, map[string]string{"Accept-Encoding": "gzip, br"})
			if rec.Code != http.StatusOK {
				t.Fatalf("%s: status %d", path, rec.Code)
			}
			if got := rec.Header().Get("Content-Type"); got != want {
				t.Errorf("%s: Content-Type %q, want %q", path, got, want)
			}
		}
	})

	// The engine treats a 404 as "try the next font"; index.html in its place
	// would cost a download and a parse failure for every font not bundled.
	t.Run("a missing build file is a 404, not index.html", func(t *testing.T) {
		for _, path := range []string{"/fonts/notosanssc/v40/absent.woff2", "/canvaskit/absent.wasm", "/assets/absent.png"} {
			if rec := get(path, nil); rec.Code != http.StatusNotFound {
				t.Errorf("%s: status %d, want 404", path, rec.Code)
			}
		}
	})

	t.Run("a range gets identity bytes", func(t *testing.T) {
		rec := get("/main.dart.js", map[string]string{"Accept-Encoding": "gzip", "Range": "bytes=0-6"})
		if rec.Code != http.StatusPartialContent || rec.Body.String() != "console" {
			t.Fatalf("status %d, body %q", rec.Code, rec.Body.String())
		}
	})
}

// TestServeWebAppWithoutBuild keeps a dev server with no built frontend
// answering 404 rather than failing.
func TestServeWebAppWithoutBuild(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.NoRoute(serveWebApp(fstest.MapFS{"stub.txt": {}}))
	rec := httptest.NewRecorder()
	engine.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/files", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("status %d, want 404", rec.Code)
	}
}

var testAssetBaseMetaRe = regexp.MustCompile(`<meta name="quark-asset-base" content="/_v/([0-9a-f]+)/" />`)

func makeVersionedWebFS(mainJS string) fstest.MapFS {
	index := `<!doctype html>
<html>
  <head>
    <base href="/" />
    <meta name="quark-asset-base" content="" />
    <link rel="apple-touch-icon" href="icons/Icon-192.png" />
    <link rel="icon" type="image/png" href="favicon.png" />
    <link rel="manifest" href="manifest.json" />
    <script src="sodium.js" async></script>
  </head>
  <body>
    <img src="icons/Icon-192.png" width="72" height="72" alt="" />
    <script src="flutter_bootstrap.js" async></script>
  </body>
</html>`
	return fstest.MapFS{
		"index.html":                        {Data: []byte(index)},
		"main.dart.js":                      {Data: []byte(mainJS)},
		"main.dart.js_1.part.js":            {Data: []byte("deferred part")},
		"sodium.js":                         {Data: []byte("sodium runtime")},
		"flutter_bootstrap.js":              {Data: []byte("bootstrap")},
		"flutter_service_worker.js":         {Data: []byte("service worker")},
		"manifest.json":                     {Data: []byte(`{"name":"Quark"}`)},
		"version.json":                      {Data: []byte(`{"version":"1.0.0"}`)},
		"favicon.png":                       {Data: []byte("\x89PNG favicon")},
		"icons/Icon-192.png":                {Data: []byte("\x89PNG icon")},
		"canvaskit/chromium/canvaskit.wasm": {Data: []byte("not really wasm")},
		"fonts/roboto/v32/roboto.woff2":     {Data: []byte("not really woff2")},
		"assets/fonts/MaterialIcons.otf":    {Data: []byte("not really otf")},
	}
}

func extractAssetBaseHash(t *testing.T, html string) string {
	t.Helper()
	m := testAssetBaseMetaRe.FindStringSubmatch(html)
	if len(m) != 2 {
		t.Fatalf("missing quark-asset-base meta tag in %q", html)
	}
	return m[1]
}

// TestServeWebAppVersionedAssets verifies #4218: entry points stay unversioned
// with no-cache while static build assets are rewritten to /_v/<hash>/... and
// served with long-lived immutable caching without breaking /frame unversioned
// paths.
func TestServeWebAppVersionedAssets(t *testing.T) {
	mainJS := strings.Repeat("console.log('quark');\n", 100)
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.NoRoute(serveWebApp(makeVersionedWebFS(mainJS)))

	doGet := func(reqPath string, headers map[string]string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, reqPath, nil)
		for k, v := range headers {
			req.Header.Set(k, v)
		}
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, req)
		return rec
	}

	var hash string
	for _, route := range []string{"/", "/photos/albums"} {
		rec := doGet(route, nil)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s = %d", route, rec.Code)
		}
		if got := rec.Header().Get("Cache-Control"); got != "no-cache" {
			t.Errorf("GET %s Cache-Control = %q, want no-cache", route, got)
		}
		etag := rec.Header().Get("ETag")
		if etag == "" {
			t.Fatalf("GET %s missing ETag", route)
		}
		body := rec.Body.String()
		gotHash := extractAssetBaseHash(t, body)
		if hash == "" {
			hash = gotHash
		} else if gotHash != hash {
			t.Errorf("GET %s hash %q != %q", route, gotHash, hash)
		}
		prefix := "/_v/" + hash + "/"
		for _, want := range []string{
			`href="/"`,
			`href="manifest.json"`,
			`src="flutter_bootstrap.js"`,
			`href="` + prefix + `icons/Icon-192.png"`,
			`href="` + prefix + `favicon.png"`,
			`src="` + prefix + `sodium.js"`,
			`src="` + prefix + `icons/Icon-192.png"`,
		} {
			if !strings.Contains(body, want) {
				t.Errorf("GET %s missing %s in body:\n%s", route, want, body)
			}
		}
		again := doGet(route, map[string]string{"If-None-Match": etag})
		if again.Code != http.StatusNotModified {
			t.Errorf("GET %s revalidation = %d, want 304", route, again.Code)
		}
	}

	prefix := "/_v/" + hash + "/"

	// Entry points stay no-cache at root and 404 under /_v/<hash>/.
	for _, entry := range []string{
		"index.html",
		"flutter_bootstrap.js",
		"flutter_service_worker.js",
		"manifest.json",
		"version.json",
	} {
		rec := doGet("/"+entry, nil)
		if rec.Code != http.StatusOK {
			t.Errorf("GET /%s = %d, want 200", entry, rec.Code)
		}
		if got := rec.Header().Get("Cache-Control"); got != "no-cache" {
			t.Errorf("GET /%s Cache-Control = %q, want no-cache", entry, got)
		}
		if again := doGet("/"+entry, map[string]string{"If-None-Match": rec.Header().Get("ETag")}); again.Code != http.StatusNotModified {
			t.Errorf("GET /%s revalidation = %d, want 304", entry, again.Code)
		}
		if blocked := doGet(prefix+entry, nil); blocked.Code != http.StatusNotFound {
			t.Errorf("GET %s%s = %d, want 404", prefix, entry, blocked.Code)
		}
	}

	// Versioned assets carry immutable cache headers, content types, and compression.
	assetTypes := map[string]struct {
		wantType   string
		compresses bool
	}{
		"main.dart.js":                      {"text/javascript", true},
		"main.dart.js_1.part.js":            {"text/javascript", true},
		"sodium.js":                         {"text/javascript", true},
		"canvaskit/chromium/canvaskit.wasm": {"application/wasm", true},
		"fonts/roboto/v32/roboto.woff2":     {"font/woff2", false},
		"assets/fonts/MaterialIcons.otf":    {"font/otf", false},
		"icons/Icon-192.png":                {"image/png", false},
		"favicon.png":                       {"image/png", false},
	}
	for rel, spec := range assetTypes {
		rec := doGet(prefix+rel, map[string]string{"Accept-Encoding": "br, gzip"})
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s%s = %d", prefix, rel, rec.Code)
		}
		if got := rec.Header().Get("Cache-Control"); got != immutableCacheControl {
			t.Errorf("GET %s%s Cache-Control = %q, want %q", prefix, rel, got, immutableCacheControl)
		}
		if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, spec.wantType) {
			t.Errorf("GET %s%s Content-Type = %q, want prefix %q", prefix, rel, got, spec.wantType)
		}
		gotEnc := rec.Header().Get("Content-Encoding")
		if spec.compresses && gotEnc != "br" {
			t.Errorf("GET %s%s Content-Encoding = %q, want br", prefix, rel, gotEnc)
		}
		if !spec.compresses && gotEnc != "" {
			t.Errorf("GET %s%s Content-Encoding = %q, want empty", prefix, rel, gotEnc)
		}
	}

	// Range requests serve identity bytes with immutable headers.
	rangeRec := doGet(prefix+"main.dart.js", map[string]string{"Accept-Encoding": "gzip", "Range": "bytes=0-6"})
	if rangeRec.Code != http.StatusPartialContent || rangeRec.Body.String() != "console" {
		t.Fatalf("range GET = %d, body %q", rangeRec.Code, rangeRec.Body.String())
	}
	if got := rangeRec.Header().Get("Cache-Control"); got != immutableCacheControl {
		t.Errorf("range Cache-Control = %q, want %q", got, immutableCacheControl)
	}

	// Missing files under /_v/ and bare /_v return 404 instead of index.html.
	for _, missing := range []string{
		"/_v",
		"/_v/",
		prefix,
		prefix + "fonts/notosanssc/v40/absent.woff2",
	} {
		if rec := doGet(missing, nil); rec.Code != http.StatusNotFound {
			t.Errorf("GET %s = %d, want 404", missing, rec.Code)
		}
	}

	// Unversioned paths remain available with no-cache for callers such as /frame.
	for _, unversioned := range []string{"/sodium.js", "/icons/Icon-192.png"} {
		rec := doGet(unversioned, nil)
		if rec.Code != http.StatusOK {
			t.Errorf("GET %s = %d, want 200", unversioned, rec.Code)
		}
		if got := rec.Header().Get("Cache-Control"); got != "no-cache" {
			t.Errorf("GET %s Cache-Control = %q, want no-cache", unversioned, got)
		}
	}
}

// TestServeWebAppUpgradeFetchesNewBuild verifies that changing an asset bundle
// invalidates the index.html ETag, shifts the /_v/<hash>/ prefix, and rejects
// stale hashes with 404.
func TestServeWebAppUpgradeFetchesNewBuild(t *testing.T) {
	gin.SetMode(gin.TestMode)
	newEngine := func(mainJS string) *gin.Engine {
		e := gin.New()
		e.NoRoute(serveWebApp(makeVersionedWebFS(mainJS)))
		return e
	}

	v1 := newEngine(strings.Repeat("console.log('v1');\n", 100))
	v2Body := strings.Repeat("console.log('v2');\n", 100)
	v2 := newEngine(v2Body)

	reqV1 := httptest.NewRequest(http.MethodGet, "/", nil)
	recV1 := httptest.NewRecorder()
	v1.ServeHTTP(recV1, reqV1)
	if recV1.Code != http.StatusOK {
		t.Fatalf("v1 GET / = %d", recV1.Code)
	}
	etag1 := recV1.Header().Get("ETag")
	hash1 := extractAssetBaseHash(t, recV1.Body.String())

	reqV2 := httptest.NewRequest(http.MethodGet, "/", nil)
	reqV2.Header.Set("If-None-Match", etag1)
	recV2 := httptest.NewRecorder()
	v2.ServeHTTP(recV2, reqV2)
	if recV2.Code != http.StatusOK {
		t.Fatalf("v2 GET / with v1 ETag = %d, want 200", recV2.Code)
	}
	etag2 := recV2.Header().Get("ETag")
	if etag2 == "" || etag2 == etag1 {
		t.Fatalf("v2 ETag = %q, want different from v1 %q", etag2, etag1)
	}
	hash2 := extractAssetBaseHash(t, recV2.Body.String())
	if hash2 == hash1 {
		t.Fatalf("v2 hash %q == v1 hash %q", hash2, hash1)
	}

	newJSReq := httptest.NewRequest(http.MethodGet, "/_v/"+hash2+"/main.dart.js", nil)
	newJSRec := httptest.NewRecorder()
	v2.ServeHTTP(newJSRec, newJSReq)
	if newJSRec.Code != http.StatusOK || newJSRec.Body.String() != v2Body {
		t.Fatalf("v2 new main.dart.js = %d, len=%d", newJSRec.Code, newJSRec.Body.Len())
	}
	if got := newJSRec.Header().Get("Cache-Control"); got != immutableCacheControl {
		t.Errorf("v2 new main.dart.js Cache-Control = %q, want %q", got, immutableCacheControl)
	}

	staleReq := httptest.NewRequest(http.MethodGet, "/_v/"+hash1+"/main.dart.js", nil)
	staleRec := httptest.NewRecorder()
	v2.ServeHTTP(staleRec, staleReq)
	if staleRec.Code != http.StatusNotFound {
		t.Errorf("stale hash GET = %d, want 404", staleRec.Code)
	}
}

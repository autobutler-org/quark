package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

const apiV0Prefix = "/api/v0"

// TestOpenAPICoverageAndSecurity verifies that the runtime Huma OpenAPI 3.1
// specification covers every mounted /api/v0 route with summary, tags, and
// security matching RoutePolicies.
func TestOpenAPICoverageAndSecurity(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	setupRouters(engine, nil, NewDeps(), policies)
	setupDocsRedirects(engine)

	// Fetch the live runtime OpenAPI 3.1 document from /openapi.json.
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/openapi.json", nil))
	if w.Code != http.StatusOK {
		t.Fatalf("GET /openapi.json status = %d, want 200", w.Code)
	}

	var spec struct {
		OpenAPI    string `json:"openapi"`
		Components struct {
			SecuritySchemes map[string]struct {
				Type   string `json:"type"`
				Scheme string `json:"scheme"`
			} `json:"securitySchemes"`
			Schemas map[string]json.RawMessage `json:"schemas"`
		} `json:"components"`
		Paths map[string]map[string]struct {
			Summary  string                `json:"summary"`
			Tags     []string              `json:"tags"`
			Security []map[string][]string `json:"security"`
		} `json:"paths"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &spec); err != nil {
		t.Fatalf("unmarshal /openapi.json: %v", err)
	}
	if !strings.HasPrefix(spec.OpenAPI, "3.1") {
		t.Fatalf("openapi = %q, want 3.1.x", spec.OpenAPI)
	}
	bearer, ok := spec.Components.SecuritySchemes["BearerAuth"]
	if !ok || bearer.Type != "http" || bearer.Scheme != "bearer" {
		t.Errorf("BearerAuth securityScheme = %+v, want http bearer", bearer)
	}
	if len(spec.Components.Schemas) == 0 {
		t.Error("expected generated component schemas in runtime OpenAPI spec")
	}

	type opInfo struct {
		summary string
		tags    []string
		secured bool
	}
	documented := make(map[string]opInfo, len(spec.Paths)*2)
	for path, ops := range spec.Paths {
		for method, op := range ops {
			secured := false
			for _, req := range op.Security {
				if _, ok := req["BearerAuth"]; ok {
					secured = true
				}
			}
			documented[strings.ToUpper(method)+" "+path] = opInfo{
				summary: op.Summary,
				tags:    op.Tags,
				secured: secured,
			}
		}
	}

	live := make(map[string]bool)
	var missing, undocumentedMeta []string
	for _, route := range engine.Routes() {
		if !strings.HasPrefix(route.Path, apiV0Prefix+"/") {
			continue
		}
		specPath := serverutil.OpenAPIPathFromGin(route.Path)
		key := strings.ToUpper(route.Method) + " " + specPath
		live[key] = true

		info, exists := documented[key]
		if !exists {
			missing = append(missing, key)
			continue
		}
		if info.summary == "" || len(info.tags) == 0 {
			undocumentedMeta = append(undocumentedMeta, key)
		}

		exempt := policies.Lookup(route.Method, route.Path).AuthExempt
		switch {
		case exempt && info.secured:
			t.Errorf("%s is marked WithAuthExempt but OpenAPI operation declares BearerAuth", key)
		case !exempt && !info.secured:
			t.Errorf("%s requires authentication but OpenAPI operation omits BearerAuth", key)
		}
	}

	if len(missing) > 0 {
		t.Errorf("%d mounted route(s) missing from runtime OpenAPI spec:\n  %s", len(missing), strings.Join(missing, "\n  "))
	}
	if len(undocumentedMeta) > 0 {
		t.Errorf("%d mounted route(s) missing OpenAPI summary or tags:\n  %s", len(undocumentedMeta), strings.Join(undocumentedMeta, "\n  "))
	}
	for key := range documented {
		if !live[key] {
			t.Errorf("stale OpenAPI operation with no live route: %s", key)
		}
	}

	// Verify /docs and legacy /swagger redirects work.
	for _, tc := range []struct {
		path     string
		wantCode int
		wantLoc  string
	}{
		{"/docs", http.StatusOK, ""},
		{"/swagger", http.StatusFound, "/docs"},
		{"/swagger/", http.StatusFound, "/docs"},
		{"/swagger/index.html", http.StatusFound, "/docs"},
		{"/swagger/doc.json", http.StatusFound, "/openapi.json"},
	} {
		rec := httptest.NewRecorder()
		engine.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, tc.path, nil))
		if rec.Code != tc.wantCode {
			t.Errorf("GET %s status = %d, want %d", tc.path, rec.Code, tc.wantCode)
		}
		if tc.wantLoc != "" && rec.Header().Get("Location") != tc.wantLoc {
			t.Errorf("GET %s Location = %q, want %q", tc.path, rec.Header().Get("Location"), tc.wantLoc)
		}
	}
}

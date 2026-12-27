package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// TestOpenAPICoverageAndSecurity verifies that the runtime Huma OpenAPI 3.1
// specification covers every mounted /api/v1 route with summary, tags, and
// security matching RoutePolicies.
func TestOpenAPICoverageAndSecurity(t *testing.T) {
	engine := testkit.NewTestEngine()
	policies := serverutil.NewRoutePolicies()
	setupRouters(engine, nil, NewDeps(), policies)
	setupDocsRedirects(engine)

	// Fetch the live runtime OpenAPI 3.1 document from /openapi.json.
	w := testkit.DoGet(engine, "/openapi.json")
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
		if !strings.HasPrefix(route.Path, apiPrefix+"/") {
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

	// Verify the API reference and the legacy redirects under it work.
	for _, tc := range []struct {
		path     string
		wantCode int
		wantLoc  string
	}{
		{"/swagger", http.StatusOK, ""},
		{"/swagger/", http.StatusFound, "/swagger"},
		{"/swagger/index.html", http.StatusFound, "/swagger"},
		{"/swagger/doc.json", http.StatusFound, "/openapi.json"},
	} {
		rec := testkit.DoGet(engine, tc.path)
		if rec.Code != tc.wantCode {
			t.Errorf("GET %s status = %d, want %d", tc.path, rec.Code, tc.wantCode)
		}
		if tc.wantLoc != "" && rec.Header().Get("Location") != tc.wantLoc {
			t.Errorf("GET %s Location = %q, want %q", tc.path, rec.Header().Get("Location"), tc.wantLoc)
		}
	}
}

// TestServerLeavesAppAddressesToTheApp fails when the server mounts a page at an
// address the app uses: the server's route wins, so a reload there would show
// its page in place of the app (#5739).
func TestServerLeavesAppAddressesToTheApp(t *testing.T) {
	source, err := os.ReadFile(filepath.Join("..", "..", "lib", "router.dart"))
	if err != nil {
		t.Fatal(err)
	}
	paths := regexp.MustCompile(`static const \w+ = '(/[^'$]*)'`).FindAllStringSubmatch(string(source), -1)
	if len(paths) < 20 {
		t.Fatalf("found %d addresses in AppRoutes, want the app's whole list", len(paths))
	}

	engine := testkit.NewTestEngine()
	setupRouters(engine, nil, NewDeps(), serverutil.NewRoutePolicies())
	setupDocsRedirects(engine)
	if err := setupStaticRoutes(engine); err != nil {
		t.Fatal(err)
	}
	mounted := map[string]bool{}
	for _, route := range engine.Routes() {
		if route.Method == http.MethodGet {
			mounted[route.Path] = true
		}
	}
	for _, path := range paths {
		if mounted[path[1]] {
			t.Errorf("the server answers GET %s, which is a page in the app", path[1])
		}
	}
}

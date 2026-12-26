package system_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"

	"github.com/gin-gonic/gin"
)

func newVersionEngine(t *testing.T) *gin.Engine {
	t.Helper()
	return testkit.NewTestEngine(testkit.WithRouter(system.NewVersionRouter()))
}

// TestGetInstalledVersion_ResponseShape verifies the response contains the
// expected JSON keys.
func TestGetInstalledVersion_ResponseShape(t *testing.T) {
	engine := newVersionEngine(t)

	w := testkit.DoGet(engine, "/api/v1/version")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version returned %d", w.Code)
	}
	var raw map[string]any
	json.Unmarshal(w.Body.Bytes(), &raw)
	for _, field := range []string{"semver", "gitCommit", "goVersion", "buildDate", "multiInstance", "updatesDisabled"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("response missing field %q", field)
		}
	}
	if raw["multiInstance"] != false || raw["updatesDisabled"] != false {
		t.Errorf("single-instance defaults = (%v, %v), want (false, false)", raw["multiInstance"], raw["updatesDisabled"])
	}
}

func TestGetInstalledVersion_MultiInstance(t *testing.T) {
	engine := testkit.NewTestEngine(testkit.WithRouter(system.NewVersionRouter(system.VersionDeps{MultiInstance: true})))
	w := testkit.DoGet(engine, "/api/v1/version")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version returned %d", w.Code)
	}
	var raw map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	if raw["multiInstance"] != true || raw["updatesDisabled"] != true {
		t.Errorf("multi-instance response = %v, want multiInstance=true, updatesDisabled=true", raw)
	}
}

// TestGetSbom_ResponseShape verifies the SBOM response has the expected
// top-level JSON structure.
func TestGetSbom_ResponseShape(t *testing.T) {
	engine := newVersionEngine(t)

	w := testkit.DoGet(engine, "/api/v1/sbom")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /sbom returned %d", w.Code)
	}
	var raw map[string]any
	json.Unmarshal(w.Body.Bytes(), &raw)
	for _, field := range []string{"goVersion", "main", "dependencies"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("SBOM response missing field %q", field)
		}
	}
}

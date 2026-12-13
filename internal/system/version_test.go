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

	w := testkit.DoGet(engine, "/api/v0/version")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /version returned %d", w.Code)
	}
	var raw map[string]any
	json.Unmarshal(w.Body.Bytes(), &raw)
	for _, field := range []string{"semver", "gitCommit", "goVersion", "buildDate"} {
		if _, ok := raw[field]; !ok {
			t.Errorf("response missing field %q", field)
		}
	}
}

// TestGetSbom_ResponseShape verifies the SBOM response has the expected
// top-level JSON structure.
func TestGetSbom_ResponseShape(t *testing.T) {
	engine := newVersionEngine(t)

	w := testkit.DoGet(engine, "/api/v0/sbom")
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

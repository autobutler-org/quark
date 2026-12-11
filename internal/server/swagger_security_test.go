package server

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// TestSwaggerSecurityMatchesRoutePolicies holds the generated Swagger spec to
// the route-attached auth policies registered by setupRouters. Swagger UI only
// offers a token for operations that declare @Security BearerAuth, so a
// handler that forgets it gets a Try-it-out that can only 401 (#2209).
func TestSwaggerSecurityMatchesRoutePolicies(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	setupRouters(engine, nil, NewDeps(), policies)

	// Map (METHOD, specPath) -> AuthExempt from the real mounted routes.
	exemptByOp := make(map[string]bool)
	for _, route := range engine.Routes() {
		if !strings.HasPrefix(route.Path, swaggerBasePath+"/") {
			continue
		}
		specPath := ginParam.ReplaceAllString(strings.TrimPrefix(route.Path, swaggerBasePath), "{$1}")
		exemptByOp[strings.ToUpper(route.Method)+" "+specPath] = policies.Lookup(route.Method, route.Path).AuthExempt
	}

	raw, err := os.ReadFile(filepath.Join("..", "..", "docs", "swagger", "swagger.json"))
	if err != nil {
		t.Fatal(err)
	}
	var spec struct {
		BasePath            string `json:"basePath"`
		SecurityDefinitions map[string]struct {
			Type string `json:"type"`
			In   string `json:"in"`
			Name string `json:"name"`
		} `json:"securityDefinitions"`
		Paths map[string]map[string]struct {
			Security []map[string][]string `json:"security"`
		} `json:"paths"`
	}
	if err := json.Unmarshal(raw, &spec); err != nil {
		t.Fatal(err)
	}

	if spec.BasePath != swaggerBasePath {
		t.Errorf("basePath = %q, want %q", spec.BasePath, swaggerBasePath)
	}
	bearer, ok := spec.SecurityDefinitions["BearerAuth"]
	if !ok || bearer.Type != "apiKey" || bearer.In != "header" || bearer.Name != "Authorization" {
		t.Errorf("BearerAuth definition = %+v, want an apiKey in the Authorization header", bearer)
	}

	for path, ops := range spec.Paths {
		for method, op := range ops {
			exempt := exemptByOp[strings.ToUpper(method)+" "+path]
			secured := false
			for _, requirement := range op.Security {
				if _, ok := requirement["BearerAuth"]; ok {
					secured = true
				}
			}
			switch {
			case exempt && secured:
				t.Errorf("%s %s is marked WithAuthExempt but its godoc declares @Security BearerAuth", method, path)
			case !exempt && !secured:
				t.Errorf("%s %s needs a session but its godoc has no @Security BearerAuth", method, path)
			}
		}
	}
}

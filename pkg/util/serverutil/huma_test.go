package serverutil_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
)

type sampleWidget struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
}

type sampleWidgetOutput struct {
	Body sampleWidget
}

type sampleWidgetInput struct {
	ID int64 `path:"id"`
}

type sampleRouter struct {
	routes []*serverutil.Route
}

func (r *sampleRouter) Routes() []*serverutil.Route { return r.routes }

func TestNewHumaAPI_ServesOpenAPI31AndTypedRoutes(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	api := serverutil.NewHumaAPI(engine, serverutil.HumaConfig{
		Title:   "Quark API",
		Version: "v0",
	})
	policies := serverutil.NewRoutePolicies()
	group := engine.Group("/api/v0")

	router := &sampleRouter{
		routes: []*serverutil.Route{
			serverutil.HumaRoute(
				huma.Operation{
					Method:  http.MethodGet,
					Path:    "/widgets/{id}",
					Summary: "Get a widget",
					Tags:    []string{"widgets"},
				},
				func(ctx context.Context, in *sampleWidgetInput) (*sampleWidgetOutput, error) {
					if _, ok := serverutil.GinContext(ctx); !ok {
						return nil, serverutil.NewHttpError(http.StatusInternalServerError, "missing gin context")
					}
					if in.ID == 404 {
						return nil, serverutil.NewHttpError(http.StatusNotFound, "widget not found")
					}
					return &sampleWidgetOutput{Body: sampleWidget{ID: in.ID, Name: "sprocket"}}, nil
				},
			),
			serverutil.ApiRoute(
				http.MethodGet,
				"/public/*filePath",
				func(c *gin.Context) *serverutil.Response {
					return serverutil.Ok().WithData(map[string]string{"path": c.Param("filePath")})
				},
				serverutil.WithAuthExempt(),
				serverutil.WithOperation(serverutil.OperationSpec{
					Summary:  "Public wildcard",
					Tags:     []string{"public"},
					Response: map[string]string{},
				}),
			),
		},
	}

	policies.RegisterRouterHuma(api, group, router)

	// Typed Huma route succeeds and returns JSON.
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/api/v0/widgets/42", nil))
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v0/widgets/42 status = %d, body = %s", w.Code, w.Body.String())
	}
	var got sampleWidget
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal widget: %v", err)
	}
	if got.ID != 42 || got.Name != "sprocket" {
		t.Fatalf("got widget %+v, want ID=42 Name=sprocket", got)
	}

	// Typed Huma route maps *HttpError to Quark's {"error":"..."} wire shape.
	wErr := httptest.NewRecorder()
	engine.ServeHTTP(wErr, httptest.NewRequest(http.MethodGet, "/api/v0/widgets/404", nil))
	if wErr.Code != http.StatusNotFound {
		t.Fatalf("GET /api/v0/widgets/404 status = %d, want 404", wErr.Code)
	}
	if !strings.Contains(wErr.Header().Get("Content-Type"), "application/json") {
		t.Fatalf("error Content-Type = %q, want application/json", wErr.Header().Get("Content-Type"))
	}
	var errBody map[string]string
	if err := json.Unmarshal(wErr.Body.Bytes(), &errBody); err != nil {
		t.Fatalf("unmarshal error body %q: %v", wErr.Body.String(), err)
	}
	if errBody["error"] != "widget not found" {
		t.Fatalf("error body = %v, want widget not found", errBody)
	}

	// OpenAPI 3.1 spec is served at /openapi.json with both operations and accurate security.
	wSpec := httptest.NewRecorder()
	engine.ServeHTTP(wSpec, httptest.NewRequest(http.MethodGet, "/openapi.json", nil))
	if wSpec.Code != http.StatusOK {
		t.Fatalf("GET /openapi.json status = %d", wSpec.Code)
	}
	var spec struct {
		OpenAPI string `json:"openapi"`
		Paths   map[string]map[string]struct {
			Summary  string                `json:"summary"`
			Security []map[string][]string `json:"security"`
		} `json:"paths"`
	}
	if err := json.Unmarshal(wSpec.Body.Bytes(), &spec); err != nil {
		t.Fatalf("unmarshal openapi.json: %v", err)
	}
	if !strings.HasPrefix(spec.OpenAPI, "3.1") {
		t.Fatalf("openapi version = %q, want 3.1.x", spec.OpenAPI)
	}
	widgetOp := spec.Paths["/api/v0/widgets/{id}"]["get"]
	if widgetOp.Summary != "Get a widget" || len(widgetOp.Security) == 0 {
		t.Fatalf("widget op = %+v, want summary and BearerAuth security", widgetOp)
	}
	publicOp := spec.Paths["/api/v0/public/{filePath}"]["get"]
	if publicOp.Summary != "Public wildcard" || len(publicOp.Security) != 0 {
		t.Fatalf("public op = %+v, want summary and empty security", publicOp)
	}

	// RoutePolicies recorded the exact Gin paths.
	if policies.Lookup(http.MethodGet, "/api/v0/widgets/:id").AuthExempt {
		t.Fatalf("widgets route should not be auth exempt")
	}
	if !policies.Lookup(http.MethodGet, "/api/v0/public/*filePath").AuthExempt {
		t.Fatalf("public route should be auth exempt")
	}
}

func TestWrapApiRoute_HeadersError(t *testing.T) {
	errWithHdr := huma.ErrorWithHeaders(
		serverutil.NewHttpError(http.StatusConflict, "offset mismatch"),
		http.Header{"X-Upload-Offset": []string{"1024"}},
	)
	wrapped := serverutil.WrapApiRoute(func(c *gin.Context) *serverutil.Response {
		return serverutil.ErrorResponse(errWithHdr)
	})
	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)
	wrapped(c)

	if w.Code != http.StatusConflict {
		t.Fatalf("status = %d, want 409", w.Code)
	}
	if got := w.Header().Get("X-Upload-Offset"); got != "1024" {
		t.Fatalf("X-Upload-Offset = %q, want 1024", got)
	}
}

func TestWrapApiRoute_PreservesExplicitNon500Status(t *testing.T) {
	gin.SetMode(gin.TestMode)
	sentinel := serverutil.NewHttpError(http.StatusNotFound, "missing")
	wrapped := serverutil.WrapApiRoute(func(c *gin.Context) *serverutil.Response {
		return serverutil.Conflict(sentinel)
	})
	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)
	wrapped(c)
	if w.Code != http.StatusConflict {
		t.Fatalf("status = %d, want %d", w.Code, http.StatusConflict)
	}
}

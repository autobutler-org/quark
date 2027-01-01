package serverutil_test

import (
	"bytes"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"syscall"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

func TestWrapApiRoute_WithData(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		return serverutil.NewResponse().
			WithStatusCode(http.StatusOK).
			WithContentType(serverutil.ContentTypeJSON).
			WithData(map[string]string{"message": "success"})
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusOK {
		t.Errorf("expected status %d, got %d", http.StatusOK, w.Code)
	}
}

func TestWrapApiRoute_StatusCodeOnly(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.DELETE("/item", serverutil.WrapApiRoute(func(c *gin.Context) *serverutil.Response {
		return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
	}))

	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodDelete, "/item", nil)
	engine.ServeHTTP(w, req)

	if w.Code != http.StatusNoContent {
		t.Errorf("expected status %d, got %d", http.StatusNoContent, w.Code)
	}
}

func TestWrapApiRoute_HTMLError(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		return serverutil.NewResponse().
			WithStatusCode(http.StatusBadRequest).
			WithContentType(serverutil.ContentTypeHTML).
			WithError(fmt.Errorf("bad request"))
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusBadRequest {
		t.Errorf("expected status %d, got %d", http.StatusBadRequest, w.Code)
	}

	if !strings.Contains(w.Body.String(), "bad request") {
		t.Errorf("expected body to contain 'bad request', got: %s", w.Body.String())
	}
}

func TestWrapApiRoute_HTMLData(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		return serverutil.NewResponse().
			WithStatusCode(http.StatusOK).
			WithContentType(serverutil.ContentTypeHTML).
			WithData("Hello World")
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusOK {
		t.Errorf("expected status %d, got %d", http.StatusOK, w.Code)
	}

	if !strings.Contains(w.Body.String(), "Hello World") {
		t.Errorf("expected body to contain 'Hello World', got: %s", w.Body.String())
	}
}

func TestWrapApiRoute_JSONError(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		return serverutil.NewResponse().
			WithStatusCode(http.StatusNotFound).
			WithContentType(serverutil.ContentTypeJSON).
			WithError(fmt.Errorf("not found"))
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusNotFound {
		t.Errorf("expected status %d, got %d", http.StatusNotFound, w.Code)
	}

	if !strings.Contains(w.Body.String(), "not found") {
		t.Errorf("expected body to contain 'not found', got: %s", w.Body.String())
	}
}

func TestWrapApiRoute_UnsupportedContentType(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		resp := serverutil.NewResponse().
			WithStatusCode(http.StatusOK).
			WithData("test")
		// Manually set an unsupported ContentType
		resp.ContentType = "application/xml"
		return resp
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusInternalServerError {
		t.Errorf("expected status %d, got %d", http.StatusInternalServerError, w.Code)
	}

	if !strings.Contains(w.Body.String(), "Unsupported content type") {
		t.Errorf("expected body to contain 'Unsupported content type', got: %s", w.Body.String())
	}
}

func TestWrapApiRoute_HttpErrorOverridesStatusCode(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		httpErr := serverutil.NewHttpError(http.StatusNotFound, "thing not found")
		return serverutil.InternalServerError(httpErr)
	}

	wrapped := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrapped(c)

	if w.Code != http.StatusNotFound {
		t.Errorf("expected status %d (from HttpError), got %d", http.StatusNotFound, w.Code)
	}

	if !strings.Contains(w.Body.String(), "thing not found") {
		t.Errorf("expected body to contain 'thing not found', got: %s", w.Body.String())
	}
}

func TestWrapApiRoute_WrappedHttpError(t *testing.T) {
	handler := func(c *gin.Context) *serverutil.Response {
		httpErr := serverutil.NewHttpError(http.StatusForbidden, "access denied")
		wrapped := fmt.Errorf("outer: %w", httpErr)
		return serverutil.InternalServerError(wrapped)
	}

	wrappedHandler := serverutil.WrapApiRoute(handler)

	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)

	wrappedHandler(c)

	if w.Code != http.StatusForbidden {
		t.Errorf("expected status %d (unwrapped from HttpError), got %d", http.StatusForbidden, w.Code)
	}
}

type mockRouter struct {
	routes []*serverutil.Route
}

func (m *mockRouter) Routes() []*serverutil.Route {
	return m.routes
}

func TestRegisterRouterWithGroup(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	group := engine.Group("/api")

	router := &mockRouter{
		routes: []*serverutil.Route{
			serverutil.NewRoute("GET", "/users", func(c *gin.Context) {
				c.String(200, "users")
			}),
		},
	}

	serverutil.RegisterRouterWithGroup(group, router)

	// Test route within group
	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/api/users", nil)
	engine.ServeHTTP(w, req)

	if w.Code != 200 {
		t.Errorf("expected status 200 for GET /api/users, got %d", w.Code)
	}
}

// statusNamingError is an error that names its own status without being an
// HttpError, as db.UnsupportedError does.
type statusNamingError struct{}

func (statusNamingError) Error() string   { return "not supported on this backend yet" }
func (statusNamingError) HTTPStatus() int { return http.StatusNotImplemented }

// An error that names a status is answered with it from any handler that
// returns it, whatever status the handler picked and however it was wrapped.
func TestWrapApiRoute_ErrorNamingItsStatus(t *testing.T) {
	wrapped := serverutil.WrapApiRoute(func(c *gin.Context) *serverutil.Response {
		return serverutil.InternalServerError(fmt.Errorf("search: %w", statusNamingError{}))
	})
	w := httptest.NewRecorder()
	c, _ := gin.CreateTestContext(w)
	wrapped(c)

	if w.Code != http.StatusNotImplemented {
		t.Errorf("status = %d, want %d", w.Code, http.StatusNotImplemented)
	}
	if want := `{"error":"search: not supported on this backend yet"}`; w.Body.String() != want {
		t.Errorf("body = %s, want %s", w.Body.String(), want)
	}
}

func TestWrapApiRoute_DeviceIOErrorRedactsHostPathAndLogs(t *testing.T) {
	gin.SetMode(gin.TestMode)
	prev := slog.Default()
	var logs bytes.Buffer
	slog.SetDefault(slog.New(slog.NewTextHandler(&logs, nil)))
	t.Cleanup(func() { slog.SetDefault(prev) })

	const hostPath = "/run/media/quark/sandisk/quark/data/files/Photos/2026"
	for _, errno := range []syscall.Errno{syscall.EIO, syscall.ENODEV, syscall.ENXIO} {
		logs.Reset()
		engine := gin.New()
		engine.POST("/folder", serverutil.WrapApiRoute(func(_ *gin.Context) *serverutil.Response {
			// Even when a handler wrapped the error in NotFound, a device I/O
			// failure answers 500 with the stable message.
			return serverutil.NotFound(&os.PathError{Op: "stat", Path: hostPath, Err: errno})
		}))

		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/folder?token=secret", nil)
		engine.ServeHTTP(w, req)

		if w.Code != http.StatusInternalServerError {
			t.Errorf("%v: status = %d, want 500", errno, w.Code)
		}
		if want := `{"error":"storage device not responding"}`; w.Body.String() != want {
			t.Errorf("%v: body = %s, want %s", errno, w.Body.String(), want)
		}
		logged := logs.String()
		if !strings.Contains(logged, hostPath) || !strings.Contains(logged, errno.Error()) {
			t.Errorf("%v: log = %q, want host path and OS error", errno, logged)
		}
		if strings.Contains(logged, "secret") {
			t.Errorf("%v: log leaked query token: %q", errno, logged)
		}
	}
}

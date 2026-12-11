package middleware_test

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// TestRequestAccountPath_ExemptAndRateLimited checks someone with no session
// can reach an auth-exempt route, and that a route marked WithAuthRateLimit
// shares the per-IP auth limiter (#1908).
func TestRequestAccountPath_ExemptAndRateLimited(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, middleware.Config{Policies: policies})

	group := engine.Group("/api/v0")
	policies.RegisterRoute(group, serverutil.NewRoute(
		http.MethodPost, "/auth/request-account",
		func(c *gin.Context) { c.Status(http.StatusCreated) },
		serverutil.WithAuthExempt(),
		serverutil.WithAuthRateLimit(),
	))
	policies.RegisterRoute(group, serverutil.NewRoute(
		http.MethodPost, "/protected",
		func(c *gin.Context) { c.Status(http.StatusOK) },
	))

	const path = "/api/v0/auth/request-account"
	if w := doMiddlewareReq(engine, httptest.NewRequest(http.MethodPost, "/api/v0/protected", nil)); w.Code != http.StatusServiceUnavailable {
		t.Fatalf("control: a non-exempt path = %d, want 503 with no database", w.Code)
	}
	if w := doMiddlewareReq(engine, httptest.NewRequest(http.MethodPost, path, nil)); w.Code != http.StatusCreated {
		t.Fatalf("anonymous request = %d, want it to reach the handler", w.Code)
	}
	for range 50 {
		if doMiddlewareReq(engine, httptest.NewRequest(http.MethodPost, path, nil)).Code == http.StatusTooManyRequests {
			return
		}
	}
	t.Error("50 requests from one IP never hit 429")
}

// TestRouteRateLimit_PerMethod checks that WithAuthRateLimit applies only to
// the HTTP method carrying the option (e.g. PUT /vault/key and DELETE /vault),
// while GET on the same path is not throttled (#3461, #3615).
func TestRouteRateLimit_PerMethod(t *testing.T) {
	for _, tc := range []struct {
		name   string
		rel    string
		method string
	}{
		{"vault key PUT", "/vault/key", http.MethodPut},
		{"vault DELETE", "/vault", http.MethodDelete},
	} {
		t.Run(tc.name, func(t *testing.T) {
			gin.SetMode(gin.TestMode)
			engine := gin.New()
			policies := serverutil.NewRoutePolicies()
			middleware.Use(engine, middleware.Config{Policies: policies})
			group := engine.Group("/api/v0")
			ok := func(c *gin.Context) { c.Status(http.StatusOK) }
			policies.RegisterRoute(group, serverutil.NewRoute(http.MethodGet, tc.rel, ok))
			policies.RegisterRoute(group, serverutil.NewRoute(tc.method, tc.rel, ok, serverutil.WithAuthRateLimit()))

			fullPath := "/api/v0" + tc.rel
			for range 50 {
				if doMiddlewareReq(engine, httptest.NewRequest(http.MethodGet, fullPath, nil)).Code == http.StatusTooManyRequests {
					t.Fatalf("GET %s hit the sign-in limit", fullPath)
				}
			}
			for range 50 {
				if doMiddlewareReq(engine, httptest.NewRequest(tc.method, fullPath, nil)).Code == http.StatusTooManyRequests {
					return
				}
			}
			t.Errorf("50 %ss on %s from one IP never hit 429", tc.method, fullPath)
		})
	}
}

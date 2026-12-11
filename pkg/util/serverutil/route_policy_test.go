package serverutil

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
)

func TestRoutePolicies_RegisterAndLookup(t *testing.T) {
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := NewRoutePolicies()

	var seenPolicy RoutePolicy
	engine.Use(func(c *gin.Context) {
		seenPolicy = policies.Lookup(c.Request.Method, c.FullPath())
		c.Next()
	})

	group := engine.Group("/api/v0")
	policies.RegisterRoute(group, ApiRoute(http.MethodPost, "/auth/login", func(*gin.Context) *Response {
		return Ok()
	}, WithAuthExempt(), WithAuthRateLimit()))
	policies.RegisterRoute(group, ApiRoute(http.MethodGet, "/thumbnails/*filePath", func(*gin.Context) *Response {
		return Ok()
	}, WithQueryToken()))
	policies.RegisterRoute(group, ApiRoute(http.MethodGet, "/files/download", func(*gin.Context) *Response {
		return Ok()
	}, WithQueryToken(), WithDownloadToken()))
	policies.RegisterRoute(group, ApiRoute(http.MethodGet, "/vault/key", func(*gin.Context) *Response {
		return Ok()
	}))
	policies.RegisterRoute(group, ApiRoute(http.MethodPut, "/vault/key", func(*gin.Context) *Response {
		return Ok()
	}, WithAuthRateLimit()))

	cases := []struct {
		method string
		target string
		want   RoutePolicy
	}{
		{http.MethodPost, "/api/v0/auth/login", RoutePolicy{AuthExempt: true, AuthRateLimit: true}},
		{http.MethodGet, "/api/v0/thumbnails/a/b.png", RoutePolicy{QueryToken: true}},
		{http.MethodGet, "/api/v0/files/download?filePath=a.txt", RoutePolicy{QueryToken: true, DownloadToken: true}},
		{http.MethodGet, "/api/v0/vault/key", RoutePolicy{}},
		{http.MethodPut, "/api/v0/vault/key", RoutePolicy{AuthRateLimit: true}},
		{http.MethodGet, "/api/v0/unknown", RoutePolicy{}},
	}
	for _, tc := range cases {
		seenPolicy = RoutePolicy{}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, httptest.NewRequest(tc.method, tc.target, nil))
		if seenPolicy != tc.want {
			t.Errorf("%s %s: policy = %+v, want %+v", tc.method, tc.target, seenPolicy, tc.want)
		}
	}
}

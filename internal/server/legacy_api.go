package server

import (
	"context"
	_ "embed"
	"net/http"
	"net/url"
	"strings"

	"github.com/gin-gonic/gin"
)

const (
	// apiPrefix is where every API route is mounted.
	apiPrefix = "/api/v1"
	// legacyAPIPrefix is where the API lived before #1355. Installed clients
	// and the browser extension still call it.
	legacyAPIPrefix = "/api/v0"
)

// legacyV0Routes is the API as it stood when it moved to /api/v1, one
// "METHOD /path" per line. It is frozen: a new endpoint is never added.
//
//go:embed legacy_v0_routes.txt
var legacyV0Routes string

// legacyRoutes holds the frozen routes as "METHOD /api/v1/path", the method
// and gin full path a request to one is routed by.
var legacyRoutes = func() map[string]bool {
	routes := map[string]bool{}
	for line := range strings.Lines(legacyV0Routes) {
		method, path, _ := strings.Cut(strings.TrimSpace(line), " ")
		routes[method+" "+apiPrefix+path] = true
	}
	return routes
}()

type legacyRequestKey struct{}

// legacyAPI serves /api/v0 requests as /api/v1 ones, inside the server: a
// redirect would lose the body of a POST and break WebSockets. It marks each
// one so onlyLegacyRoutes can refuse what /api/v0 never had. It wraps the
// engine because gin routes a request before any middleware runs.
func legacyAPI(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rest, ok := strings.CutPrefix(r.URL.Path, legacyAPIPrefix+"/")
		if !ok {
			next.ServeHTTP(w, r)
			return
		}
		legacy := r.WithContext(context.WithValue(r.Context(), legacyRequestKey{}, true))
		legacy.URL = new(url.URL)
		*legacy.URL = *r.URL
		legacy.URL.Path = apiPrefix + "/" + rest
		// Go ignores a RawPath that does not decode to Path.
		legacy.URL.RawPath = strings.Replace(r.URL.RawPath, legacyAPIPrefix, apiPrefix, 1)
		next.ServeHTTP(w, legacy)
	})
}

// onlyLegacyRoutes answers 404 to a request that came in under /api/v0 for a
// route that is not in the frozen list. A request no route matched is left to
// the CORS preflight and not-found handling every other one gets.
func onlyLegacyRoutes(c *gin.Context) {
	legacy, _ := c.Request.Context().Value(legacyRequestKey{}).(bool)
	if legacy && c.FullPath() != "" && !legacyRoutes[c.Request.Method+" "+c.FullPath()] {
		c.AbortWithStatusJSON(http.StatusNotFound, gin.H{"error": "not found"})
	}
}

package server

import (
	"encoding/json"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
)

const apiDescription = "The REST API a Quark device serves to its Flutter clients. Every endpoint except " +
	"/api/v0/auth/setup, /api/v0/auth/login, /api/v0/auth/salt, /api/v0/auth/recover, /api/v0/auth/recover/keys, " +
	"/api/v0/auth/recover/vault-key, /api/v0/auth/request-account and /api/v0/auth/status needs a session token. " +
	"Sign in with POST /api/v0/auth/login, then pass the token as a Bearer credential in the Authorization header. " +
	"Login takes the auth key a client derives from the password and the salt GET /api/v0/auth/salt returns; " +
	"the password alone is refused with 426 (#2430). A script gets that key from quark auth-key, " +
	"given this Quark's address as --host and the username as -u (#2713)."

func newHumaAPI(engine *gin.Engine) huma.API {
	return serverutil.NewHumaAPI(engine, serverutil.HumaConfig{
		Title:       "Quark API",
		Version:     "v0",
		Description: apiDescription,
	})
}

func setupDocsRedirects(router *gin.Engine) {
	router.GET("/swagger", func(c *gin.Context) {
		c.Redirect(http.StatusFound, "/docs")
	})
	router.GET("/swagger/", func(c *gin.Context) {
		c.Redirect(http.StatusFound, "/docs")
	})
	router.GET("/swagger/:any", func(c *gin.Context) {
		if c.Param("any") == "doc.json" {
			c.Redirect(http.StatusFound, "/openapi.json")
			return
		}
		c.Redirect(http.StatusFound, "/docs")
	})
}

// OpenAPISpec builds the runtime OpenAPI 3.1 document from all mounted /api/v0
// routers without starting the HTTP server or opening the database.
func OpenAPISpec() *huma.OpenAPI {
	gin.SetMode(gin.ReleaseMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	api := setupRouters(engine, nil, NewDeps(), policies)
	return api.OpenAPI()
}

// OpenAPIJSON returns the formatted runtime OpenAPI 3.1 JSON document for all
// mounted /api/v0 routes.
func OpenAPIJSON() ([]byte, error) {
	return json.MarshalIndent(OpenAPISpec(), "", "  ")
}

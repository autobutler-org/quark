package testkit

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

type adminRouterMount struct {
	deps    deputil.Dependencies
	routers []serverutil.Router
}

type engineConfig struct {
	deps         deputil.Dependencies
	principalFn  func(*gin.Context) accessutil.Principal
	userID       int64
	username     string
	sessionID    string
	sessionToken string
	middleware   []gin.HandlerFunc
	routers      []serverutil.Router
	adminRouters []adminRouterMount
}

func (c engineConfig) hasContextInjection() bool {
	return c.deps != nil ||
		c.principalFn != nil ||
		c.userID != 0 ||
		c.username != "" ||
		c.sessionID != "" ||
		c.sessionToken != ""
}

func buildJSONRequest(method, path string, body any) *http.Request {
	var raw []byte
	switch v := body.(type) {
	case nil:
	case string:
		raw = []byte(v)
	case []byte:
		raw = v
	default:
		var err error
		raw, err = json.Marshal(v)
		if err != nil {
			panic(fmt.Sprintf("testkit: marshal JSON body: %v", err))
		}
	}
	var req *http.Request
	if len(raw) > 0 {
		req = httptest.NewRequest(method, path, bytes.NewReader(raw))
		req.Header.Set("Content-Type", "application/json")
	} else {
		req = httptest.NewRequest(method, path, nil)
	}
	return req
}

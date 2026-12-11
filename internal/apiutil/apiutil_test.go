package apiutil

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

func newTestContext(rawURL string) *gin.Context {
	gin.SetMode(gin.TestMode)
	c, _ := gin.CreateTestContext(httptest.NewRecorder())
	c.Request = httptest.NewRequest(http.MethodGet, rawURL, nil)
	return c
}

func TestCallerHelpers(t *testing.T) {
	c := newTestContext("/test")
	if id, resp := CallerID(c); id != 0 || resp == nil || resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("empty context CallerID = %d, %+v; want 0, 401", id, resp)
	}
	if _, resp := Principal(c); resp == nil || resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("empty context Principal resp = %+v; want 401", resp)
	}

	ctxutil.With(c, "principal", accessutil.Principal{UserID: 7, IsAdmin: true})
	if id, resp := CallerID(c); id != 7 || resp != nil {
		t.Fatalf("principal-only CallerID = %d, %+v; want 7, nil", id, resp)
	}
	if p, resp := Principal(c); p.UserID != 7 || !p.IsAdmin || resp != nil {
		t.Fatalf("Principal = %+v, %+v; want user 7 admin", p, resp)
	}

	ctxutil.With(c, "userID", int64(9))
	if got := OptionalCallerID(c); got != 9 {
		t.Errorf("OptionalCallerID with explicit userID = %d; want 9", got)
	}
}

func TestParseLimit(t *testing.T) {
	for _, tc := range []struct {
		url  string
		want int64
	}{
		{"/x", 0},
		{"/x?limit=25", 25},
		{"/x?limit=abc", 0},
	} {
		if got := ParseLimit(newTestContext(tc.url)); got != tc.want {
			t.Errorf("ParseLimit(%q) = %d; want %d", tc.url, got, tc.want)
		}
	}
}

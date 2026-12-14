package apiutil

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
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

type stubAppQuerier struct {
	db.Querier
	byUser map[int64][]string
	err    error
}

func (s *stubAppQuerier) ListUserAppGrants(_ context.Context, userID int64) ([]string, error) {
	if s.err != nil {
		return nil, s.err
	}
	return s.byUser[userID], nil
}

func TestRequireApp(t *testing.T) {
	c := newTestContext("/test")
	if resp := RequireApp(c, nil, authutil.AppFiles); resp != nil {
		t.Fatalf("unauthenticated caller got %+v, want nil", resp)
	}

	ctxutil.With(c, "userID", int64(5))
	if resp := RequireApp(c, nil, authutil.AppFiles); resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("nil db got %+v, want 503", resp)
	}
	if resp := RequireApp(c, &db.DatabaseSqlc{}, authutil.AppFiles); resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("nil queries got %+v, want 503", resp)
	}

	errDB := &db.DatabaseSqlc{Queries: &stubAppQuerier{err: errors.New("pq: secret host/path")}}
	if resp := RequireApp(c, errDB, authutil.AppFiles); resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("db err got %+v, want 503", resp)
	} else if resp.Error == nil || resp.Error.Error() != "service unavailable" {
		t.Fatalf("db err message = %v, want %q", resp.Error, "service unavailable")
	}

	// Admin privilege is not an app grant exemption (#4115).
	adminCtx := newTestContext("/admin-as-user")
	ctxutil.With(adminCtx, "principal", accessutil.Principal{UserID: 7, IsAdmin: true})
	stubDB := &db.DatabaseSqlc{Queries: &stubAppQuerier{
		byUser: map[int64][]string{
			7: {authutil.AppChat},
			8: {authutil.AppPhotos},
		},
	}}
	resp := RequireApp(adminCtx, stubDB, authutil.AppFiles)
	if resp == nil || resp.StatusCode != http.StatusForbidden {
		t.Fatalf("admin without files got %+v, want 403", resp)
	}
	if !errors.Is(resp.Error, authutil.ErrAppNotGranted) {
		t.Fatalf("403 err = %v, want %v", resp.Error, authutil.ErrAppNotGranted)
	}

	memberCtx := newTestContext("/member")
	ctxutil.With(memberCtx, "userID", int64(8))
	if resp := RequireApp(memberCtx, stubDB, authutil.AppFiles, authutil.AppPhotos); resp != nil {
		t.Fatalf("member with photos got %+v, want nil", resp)
	}
}

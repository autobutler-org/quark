package settings_test

import (
	"bytes"
	"net/http"
	"strconv"
	"testing"

	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

const measurePath = "/api/v1/settings/remote-access/measure"

// measureEngine mounts the settings routes for a signed-in member. The
// server's auth middleware, not the handler, turns a signed-out caller away.
func measureEngine() *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			ctxutil.With(c, "principal", accessutil.Principal{UserID: 2, IsAdmin: false})
		}),
		testkit.WithRouter(settingspkg.NewRouter(settingspkg.Deps{})),
	)
}

// TestRemoteAccessMeasure_SendsExactlyTheBytesAsked pins what the app times
// (#4469): the size it asked for, declared up front, never cached, to any
// signed-in account.
func TestRemoteAccessMeasure_SendsExactlyTheBytesAsked(t *testing.T) {
	// 150000 is more than two blocks, so the payload wraps the block.
	for _, n := range []int{1, 150000} {
		w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes="+strconv.Itoa(n), nil)
		if w.Code != http.StatusOK {
			t.Fatalf("bytes=%d: status = %d, want 200: %s", n, w.Code, w.Body.String())
		}
		if got := w.Body.Len(); got != n {
			t.Errorf("bytes=%d: body is %d bytes", n, got)
		}
		if got := w.Header().Get("Content-Length"); got != strconv.Itoa(n) {
			t.Errorf("bytes=%d: Content-Length = %q", n, got)
		}
		if got := w.Header().Get("Content-Type"); got != "application/octet-stream" {
			t.Errorf("bytes=%d: Content-Type = %q", n, got)
		}
		if got := w.Header().Get("Cache-Control"); got != "no-store" {
			t.Errorf("bytes=%d: Cache-Control = %q", n, got)
		}
	}
}

// TestRemoteAccessMeasure_DefaultsToTenMiB is the size the measurement
// plan times when the app names none.
func TestRemoteAccessMeasure_DefaultsToTenMiB(t *testing.T) {
	w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath, nil)
	if w.Code != http.StatusOK || w.Body.Len() != 10<<20 {
		t.Fatalf("status = %d with %d bytes, want 200 with %d", w.Code, w.Body.Len(), 10<<20)
	}
}

// TestRemoteAccessMeasure_PayloadDoesNotCompress guards the number itself: a
// payload of zeros would shrink under any compression on the way and report
// a speed the connection does not have.
func TestRemoteAccessMeasure_PayloadDoesNotCompress(t *testing.T) {
	w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes=4096", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", w.Code)
	}
	if bytes.Count(w.Body.Bytes(), []byte{0}) > 256 {
		t.Errorf("payload is mostly zeros")
	}
}

// TestRemoteAccessMeasure_RefusesBadSizes bounds one check: nothing, a
// negative, a non-number, and anything over 32 MiB are refused.
func TestRemoteAccessMeasure_RefusesBadSizes(t *testing.T) {
	for _, raw := range []string{"0", "-1", "ten", "1.5", strconv.Itoa(32<<20 + 1)} {
		w := testkit.DoJSON(measureEngine(), http.MethodGet, measurePath+"?bytes="+raw, nil)
		if w.Code != http.StatusBadRequest {
			t.Errorf("bytes=%s: status = %d, want 400", raw, w.Code)
		}
	}
}

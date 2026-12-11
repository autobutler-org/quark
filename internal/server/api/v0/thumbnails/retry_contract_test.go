package v0_thumbnails_test

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_thumbnails "github.com/autobutler-org/quark/internal/server/api/v0/thumbnails"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestGetThumbnail_RetryContract pins the response a client uses to decide
// whether to retry: only a temporarily busy thumbnail carries Retry-After.
func TestGetThumbnail_RetryContract(t *testing.T) {
	for _, tt := range []struct {
		name       string
		source     []byte
		status     int
		retryAfter string
		busy       bool
	}{
		{name: "missing", status: http.StatusNotFound},
		{name: "corrupt", source: []byte("not a PNG"), status: http.StatusInternalServerError},
		{name: "busy", source: pngBytes(t), status: http.StatusServiceUnavailable, retryAfter: "5", busy: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("HOME", t.TempDir())
			registry, fsys := testkit.NewMemRegistry(t)
			if tt.source != nil {
				if err := fsys.Write(context.Background(), "photo.png", bytes.NewReader(tt.source), vfs.WriteOptions{}); err != nil {
					t.Fatal(err)
				}
			}
			deps := deputil.NewDependencies().
				WithDatabase(dbtest.NewDB(t)).
				WithVFSRegistry(registry)
			if tt.busy {
				sem := iosemutil.NewWithConcurrency(1)
				if !sem.AcquireDefault(context.Background()) {
					t.Fatal("failed to occupy IO semaphore")
				}
				t.Cleanup(sem.Release)
				deps = deps.WithIOSemaphore(sem)
			}

			engine := testkit.NewTestEngine(
				testkit.WithDeps(deps),
				testkit.WithSystemPrincipal(),
				testkit.WithRouter(v0_thumbnails.NewRouter()),
			)

			req := httptest.NewRequest(http.MethodGet, "/api/v0/thumbnails/photo.png", nil)
			if tt.busy {
				ctx, cancel := context.WithCancel(req.Context())
				cancel()
				req = req.WithContext(ctx)
			}
			w := httptest.NewRecorder()
			engine.ServeHTTP(w, req)
			if w.Code != tt.status {
				t.Fatalf("status = %d, want %d: %s", w.Code, tt.status, w.Body.String())
			}
			if got := w.Header().Get("Retry-After"); got != tt.retryAfter {
				t.Errorf("Retry-After = %q, want %q", got, tt.retryAfter)
			}
		})
	}
}

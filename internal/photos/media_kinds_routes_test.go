package photos_test

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestMediaKinds_Routes: GET /photos/kinds counts the library by media kind,
// GET /photos?kind= lists one kind, videos included without includeVideos,
// and an unknown kind is a 400 (#4178).
func TestMediaKinds_Routes(t *testing.T) {
	ctx := context.Background()
	reg, mem := testkit.NewMemRegistry(t)
	for _, name := range []string{"beach.jpg", "Screenshot_1.png", "DCIM/Screenshots/IMG_2.jpg", "DSC_3.NEF", "clip.mp4"} {
		if err := mem.Write(ctx, name, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    dbtest.NewDB(t),
			VFSRegistry: reg,
		})),
	)

	w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos/kinds", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/kinds returned %d: %s", w.Code, w.Body.String())
	}
	var counts photos.MediaKindCountsResponse
	if err := json.Unmarshal(w.Body.Bytes(), &counts); err != nil {
		t.Fatal(err)
	}
	if counts.Counts["screenshots"] != 2 || counts.Counts["raw"] != 1 || counts.Counts["videos"] != 1 ||
		counts.Counts["selfies"] != 0 || counts.Pending != 5 {
		t.Fatalf("counts = %+v", counts)
	}

	for kind, want := range map[string]int{"screenshots": 2, "videos": 1, "raw": 1, "selfies": 0} {
		w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos?kind="+kind, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("kind=%s returned %d: %s", kind, w.Code, w.Body.String())
		}
		var page photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
			t.Fatal(err)
		}
		if page.Total != want || len(page.Photos) != want {
			t.Errorf("kind=%s lists %d (total %d), want %d", kind, len(page.Photos), page.Total, want)
		}
	}

	if w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos?kind=stickers", nil); w.Code != http.StatusBadRequest {
		t.Errorf("kind=stickers returned %d, want 400", w.Code)
	}
}

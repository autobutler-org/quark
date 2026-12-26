package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestListPhotos_SortAndOrder verifies sort and order query parameters reach
// the service and that sort=taken reports takenAt and pendingDates (#2592).
func TestListPhotos_SortAndOrder(t *testing.T) {
	reg, mem := testkit.NewMemRegistry(t)
	database := dbtest.NewDB(t)
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    database,
			VFSRegistry: reg,
		})),
	)

	ctx := context.Background()
	taken := map[string]time.Time{
		"charlie.jpg": time.Date(2019, 7, 4, 12, 0, 0, 0, time.UTC),
		"alpha.jpg":   time.Date(2023, 1, 1, 12, 0, 0, 0, time.UTC),
	}
	for _, name := range []string{"charlie.jpg", "alpha.jpg"} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
		if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: name, TakenAt: sql.NullTime{Time: taken[name], Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}

	cases := []struct {
		name        string
		query       string
		wantFirst   string
		wantTakenAt int64
	}{
		{"name asc", "?sort=name&order=asc", "alpha.jpg", 0},
		{"taken asc", "?sort=taken&order=asc", "charlie.jpg", taken["charlie.jpg"].Unix()},
		{"taken desc", "?sort=taken&order=desc", "alpha.jpg", taken["alpha.jpg"].Unix()},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos"+tc.query, nil)
			if w.Code != http.StatusOK {
				t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
			}
			var resp photos.PaginatedPhotosResponse
			if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
				t.Fatalf("unmarshal: %v", err)
			}
			if len(resp.Photos) != 2 || resp.Photos[0].FileName != tc.wantFirst {
				t.Fatalf("photos = %+v, want %q first", resp.Photos, tc.wantFirst)
			}
			if resp.Photos[0].TakenAt != tc.wantTakenAt {
				t.Errorf("first takenAt = %d, want %d", resp.Photos[0].TakenAt, tc.wantTakenAt)
			}
			if resp.PendingDates != 0 {
				t.Errorf("pendingDates = %d, want 0", resp.PendingDates)
			}
		})
	}
}

// TestListPhotos_IncludeVideosIsOptIn pins #3428's contract: a plain listing
// is images only, which is all an app installed before videos were listed can
// open, and includeVideos=true adds the videos, each flagged isVideo.
func TestListPhotos_IncludeVideosIsOptIn(t *testing.T) {
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	for name, content := range map[string]string{"a.jpg": "img", "clip.mp4": "vid"} {
		if err := mem.Write(ctx, "/"+name, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
	}
	list := func(url string) map[string]bool {
		t.Helper()
		w := doPhotosReq(engine, http.MethodGet, url, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("%s returned %d: %s", url, w.Code, w.Body.String())
		}
		var resp photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatalf("unmarshal: %v", err)
		}
		got := map[string]bool{}
		for _, p := range resp.Photos {
			got[p.FileName] = p.IsVideo
		}
		if resp.Total != len(got) {
			t.Errorf("%s: total %d, listed %d", url, resp.Total, len(got))
		}
		return got
	}

	if got := list("/api/v1/photos"); len(got) != 1 || got["a.jpg"] {
		t.Errorf("plain listing = %v, want only a.jpg as a photo", got)
	}
	got := list("/api/v1/photos?includeVideos=true")
	if len(got) != 2 || got["a.jpg"] || !got["clip.mp4"] {
		t.Errorf("includeVideos listing = %v, want a.jpg as a photo and clip.mp4 as a video", got)
	}
}

// TestListPhotos_SkipsBackups omits backup runs under backups/ while keeping
// photos inside nested user folders named backups (#4372).
func TestListPhotos_SkipsBackups(t *testing.T) {
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	for _, relPath := range []string{
		"/a.jpg",
		"/albums/backups/nested.jpg",
		"/backups/2026-11-09 06.38/Quark/copy.jpg",
	} {
		if err := mem.Write(ctx, relPath, strings.NewReader("img"), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatalf("seed %s: %v", relPath, err)
		}
	}

	w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list returned %d: %s", w.Code, w.Body.String())
	}
	var resp photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("unmarshal: %v", err)
	}
	got := map[string]bool{}
	for _, p := range resp.Photos {
		got[p.RelPath] = true
	}
	if len(got) != 2 || !got["a.jpg"] || !got["albums/backups/nested.jpg"] {
		t.Fatalf("photos = %v, want a.jpg and albums/backups/nested.jpg only", got)
	}
}

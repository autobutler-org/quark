package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// takenRangeNames lists the photos taken within from and to, oldest first,
// and returns the response and the paths in order.
func takenRangeNames(t *testing.T, h photoHarness, from, to time.Time, extra string) (photos.PaginatedPhotosResponse, []string) {
	t.Helper()
	q := url.Values{
		"sort":      {"taken"},
		"order":     {"asc"},
		"takenFrom": {from.Format(time.RFC3339)},
		"takenTo":   {to.Format(time.RFC3339)},
	}
	w := h.do(http.MethodGet, "/api/v0/photos?"+q.Encode()+extra, "")
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d: %s", w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, p := range page.Photos {
		names = append(names, p.RelPath)
	}
	return page, names
}

// TestListPhotos_TakenRange is #4830's backend: takenFrom and takenTo keep
// the photos the caller can see that were taken in the span, by the dates
// already recorded. A photo they cannot read or archived stays out, and a
// photo never dated is counted as pending without its file being opened.
func TestListPhotos_TakenRange(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	from := time.Date(2025, time.June, 14, 15, 0, 0, 0, time.FixedZone("", -4*3600))
	to := from.Add(2 * time.Hour)
	dated := map[string]time.Time{
		"shared/start.jpg":       from,
		"shared/during.jpg":      from.Add(time.Hour),
		"shared/end.jpg":         to,
		"shared/before.jpg":      from.Add(-time.Minute),
		"shared/archived.jpg":    from.Add(30 * time.Minute),
		"private/not-shared.jpg": from.Add(30 * time.Minute),
	}
	for rel, at := range dated {
		h.writeJPEG(t, rel)
		if err := h.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: rel, TakenAt: sql.NullTime{Time: at.UTC(), Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Never dated: asking about a span never opens a file to read a date.
	h.writeJPEG(t, "shared/undated.jpg")
	// A video counts by its date added.
	video := filepath.Join(h.filesDir, "shared", "clip.mp4")
	if err := os.WriteFile(video, []byte("not really a video"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(video, from.Add(90*time.Minute), from.Add(90*time.Minute)); err != nil {
		t.Fatal(err)
	}
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPost, "/api/v0/photos/visibility",
		`{"state":"archived","marked":true,"photos":[{"serial":"","relPath":"shared/archived.jpg"}]}`); w.Code != http.StatusOK {
		t.Fatalf("archive = %d: %s", w.Code, w.Body.String())
	}

	page, names := takenRangeNames(t, h, from, to, "")
	if want := []string{"shared/start.jpg", "shared/during.jpg"}; !slices.Equal(names, want) || page.Total != len(want) {
		t.Errorf("span = %v (total %d), want %v", names, page.Total, want)
	}
	if page.Photos[0].TakenAt != from.Unix() {
		t.Errorf("takenAt = %d, want %d", page.Photos[0].TakenAt, from.Unix())
	}
	// shared/a.jpg and shared/sub/b.jpg come with the harness, undated too.
	if page.PendingDates != 3 {
		t.Errorf("pendingDates = %d, want the 3 undated photos the caller can read", page.PendingDates)
	}
	states, err := h.database.Queries.ListPhotoHashStates(ctx)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range states {
		if row.RelPath == "shared/undated.jpg" {
			t.Errorf("the span read %s's date; it should only read recorded dates", row.RelPath)
		}
	}

	if _, names = takenRangeNames(t, h, from, to, "&includeVideos=true"); !slices.Equal(names, []string{"shared/start.jpg", "shared/during.jpg", "shared/clip.mp4"}) {
		t.Errorf("span with videos = %v, want the clip last", names)
	}

	// The archive is its own collection, and the span applies there too.
	if _, names = takenRangeNames(t, h, from, to, "&collection=archived"); !slices.Equal(names, []string{"shared/archived.jpg"}) {
		t.Errorf("archived span = %v, want the archived photo", names)
	}
}

// TestListPhotos_TakenRangeRefusesABadRange: a time that is not RFC 3339, or
// a span that ends before it starts, is a 400.
func TestListPhotos_TakenRangeRefusesABadRange(t *testing.T) {
	h := newPhotoHarness(t)
	for _, q := range []string{
		"takenFrom=yesterday",
		"takenTo=2025-06-14",
		"takenFrom=2025-06-14T12:00:00Z&takenTo=2025-06-14T12:00:00Z",
		"takenFrom=2025-06-14T12:00:00Z&takenTo=2025-06-13T12:00:00Z",
	} {
		if w := h.do(http.MethodGet, "/api/v0/photos?"+q, ""); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", q, w.Code)
		}
	}
	if w := h.do(http.MethodGet, "/api/v0/photos?takenFrom=2025-06-14T12:00:00Z", ""); w.Code != http.StatusOK {
		t.Errorf("open-ended span = %d, want 200", w.Code)
	}
}

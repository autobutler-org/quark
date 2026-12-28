package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
)

// TestIsScreenshotPath: a screenshot is told by its name or its folder, the
// clues the Screenshots collection preset uses, ignoring case.
func TestIsScreenshotPath(t *testing.T) {
	t.Parallel()
	for relPath, want := range map[string]bool{
		"Screenshot_20260101-120000.png":      true,
		"Pictures/Screen Shot 2026-01-01.png": true,
		"Pictures/screen_shot_1.png":          true,
		"DCIM/Screenshots/IMG_1.jpg":          true,
		"phone/screen shots/2026/a.png":       true,
		"DCIM/Camera/IMG_1.jpg":               false,
		"Screenshots.jpg":                     true,
		"holiday/my screenshot of a cat.jpg":  false,
	} {
		if got := photos.IsScreenshotPath(relPath); got != want {
			t.Errorf("IsScreenshotPath(%q) = %v, want %v", relPath, got, want)
		}
	}
}

// cleanupNames is each section of q as file names, in order.
func cleanupNames(q photos.CleanupQueue) (bursts [][]string, screenshots, videos []string) {
	for _, b := range q.Bursts {
		var frames []string
		for _, p := range b.Photos {
			frames = append(frames, p.RelPath)
		}
		bursts = append(bursts, frames)
	}
	for _, p := range q.Screenshots {
		screenshots = append(screenshots, p.RelPath)
	}
	for _, p := range q.LargeVideos {
		videos = append(videos, p.RelPath)
	}
	return bursts, screenshots, videos
}

// TestListCleanup_Sections: bursts come as sets, newest first; screenshots
// are told by name and folder, and a screenshot that is a burst frame stays
// in its burst; only the videos of at least LargeVideoMinBytes are listed,
// largest first. Nothing else is in the queue (#3500).
func TestListCleanup_Sections(t *testing.T) {
	t.Parallel()
	files := map[string]string{
		"party/b1.jpg": "x", "party/b2.jpg": "x", "party/b3.jpg": "x",
		"Screenshots/s1.png": "x", "Screenshots/s2.png": "x",
		"Screenshot_2026.png": "x", "Pictures/Screen Shot 1.png": "x",
		"holiday.jpg": "x",
		"big.mp4":     "x", "huge.mov": "x", "small.mp4": "x",
	}
	registry := twoDevices(t, files, nil)
	database := dbtest.NewDB(t)
	// A burst at noon and another, of two screenshots, an hour later.
	for name, at := range map[string]time.Duration{
		"party/b1.jpg": 0, "party/b2.jpg": time.Second, "party/b3.jpg": 2 * time.Second,
		"Screenshots/s1.png": time.Hour, "Screenshots/s2.png": time.Hour + 500*time.Millisecond,
	} {
		if err := database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath: name, Dhash: sql.NullString{String: stackHash, Valid: true},
			TakenAt: sql.NullTime{Time: stackStart.Add(at), Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// The index carries sizes no test should have to write.
	index := indexutil.NewFileIndex(dbtest.NewDB(t))
	index.Build(context.Background(), registry)
	now := time.Now().UnixNano()
	index.HandleAdd("", "big.mp4", photos.LargeVideoMinBytes, now)
	index.HandleAdd("", "huge.mov", 4*photos.LargeVideoMinBytes, now)
	index.HandleAdd("", "small.mp4", photos.LargeVideoMinBytes-1, now)

	queue, err := photos.ListCleanup(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
		Queries: database.Queries, Index: index,
	})
	if err != nil {
		t.Fatal(err)
	}
	bursts, screenshots, videos := cleanupNames(queue)
	if want := "[[Screenshots/s1.png Screenshots/s2.png] [party/b1.jpg party/b2.jpg party/b3.jpg]]"; fmt.Sprint(bursts) != want {
		t.Errorf("bursts = %v, want %v", bursts, want)
	}
	if got := fmt.Sprint(screenshots); got != "[Pictures/Screen Shot 1.png Screenshot_2026.png]" &&
		got != "[Screenshot_2026.png Pictures/Screen Shot 1.png]" {
		t.Errorf("screenshots = %v, want the two named ones and no burst frame", screenshots)
	}
	if fmt.Sprint(videos) != "[huge.mov big.mp4]" {
		t.Errorf("large videos = %v, want huge.mov then big.mp4", videos)
	}
	if queue.BurstTotal != 2 || queue.ScreenshotTotal != 2 || queue.LargeVideoTotal != 2 {
		t.Errorf("totals = %d, %d, %d; want 2, 2, 2", queue.BurstTotal, queue.ScreenshotTotal, queue.LargeVideoTotal)
	}
	if queue.LargeVideos[0].Size != 4*photos.LargeVideoMinBytes || !queue.LargeVideos[0].IsVideo {
		t.Errorf("first large video = %+v, want huge.mov's size, as a video", queue.LargeVideos[0])
	}
	if queue.Bursts[1].Photos[0].TakenAt != stackStart.Unix() {
		t.Errorf("first frame taken at %d, want %d", queue.Bursts[1].Photos[0].TakenAt, stackStart.Unix())
	}
}

// TestListCleanup_Empty: a library with nothing to clean up answers three
// empty lists, never null.
func TestListCleanup_Empty(t *testing.T) {
	t.Parallel()
	queue, err := photos.ListCleanup(photos.ListPhotosParams{
		Ctx: context.Background(), Registry: twoDevices(t, map[string]string{"a.jpg": "x"}, nil),
		Access: systemAccess(t), Queries: dbtest.NewDB(t).Queries,
	})
	if err != nil {
		t.Fatal(err)
	}
	if queue.Bursts == nil || queue.Screenshots == nil || queue.LargeVideos == nil ||
		len(queue.Bursts)+len(queue.Screenshots)+len(queue.LargeVideos) != 0 {
		t.Errorf("queue = %+v, want three empty lists", queue)
	}
}

// cleanupResponse is GET /photos/cleanup as the client reads it.
type cleanupResponse struct {
	Bursts []struct {
		ID     string `json:"id"`
		Photos []struct {
			RelPath  string  `json:"relPath"`
			Favorite bool    `json:"favorite"`
			AlbumIDs []int64 `json:"albumIds"`
		} `json:"photos"`
	} `json:"bursts"`
	Screenshots []struct {
		RelPath string `json:"relPath"`
		Size    int64  `json:"size"`
	} `json:"screenshots"`
	ScreenshotTotal int `json:"screenshotTotal"`
	LargeVideos     []struct {
		RelPath string `json:"relPath"`
	} `json:"largeVideos"`
}

func (h photoHarness) cleanup(t *testing.T) cleanupResponse {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos/cleanup", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/cleanup = %d: %s", w.Code, w.Body.String())
	}
	var got cleanupResponse
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

// TestCleanupRoute_OnlyWhatTheCallerReads: the queue lists only what the
// caller can read, and the burst frames carry the caller's favorite, for the
// confirmation to say what the kept frame gains.
func TestCleanupRoute_OnlyWhatTheCallerReads(t *testing.T) {
	h := newPhotoHarness(t)
	h.grant(t, "shared", accessutil.Owner)
	h.writeJPEG(t, "shared/Screenshot_1.jpg")
	h.writeJPEG(t, "private/Screenshot_2.jpg")
	for name, at := range map[string]time.Duration{"shared/a.jpg": 0, "shared/a2.jpg": time.Second} {
		h.writeJPEG(t, name)
		if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath: name, Dhash: sql.NullString{String: stackHash, Valid: true},
			TakenAt: sql.NullTime{Time: stackStart.Add(at), Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if err := h.database.Queries.AddFavorite(context.Background(), db.AddFavoriteParams{
		UserID: h.userID, DeviceSerial: "", RelPath: "shared/a2.jpg",
	}); err != nil {
		t.Fatal(err)
	}

	admin := h.cleanup(t)
	if admin.ScreenshotTotal != 2 {
		t.Errorf("admin screenshots = %+v, want both", admin.Screenshots)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	member := h.cleanup(t)
	if len(member.Screenshots) != 1 || member.Screenshots[0].RelPath != "shared/Screenshot_1.jpg" || member.Screenshots[0].Size == 0 {
		t.Errorf("member screenshots = %+v, want shared/Screenshot_1.jpg with its size", member.Screenshots)
	}
	if len(member.Bursts) != 1 || len(member.Bursts[0].Photos) != 2 {
		t.Fatalf("member bursts = %+v, want shared/a.jpg and shared/a2.jpg", member.Bursts)
	}
	for _, p := range member.Bursts[0].Photos {
		if p.Favorite != (p.RelPath == "shared/a2.jpg") || p.AlbumIDs == nil {
			t.Errorf("frame %+v, want only a2 a favorite, and albumIds a list", p)
		}
	}
	if member.LargeVideos == nil {
		t.Error("largeVideos = null, want an empty list")
	}
}

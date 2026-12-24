package server

import (
	"context"
	"net/http"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// TestAppGrants_MusicVideosFeeds pins what each of the three opens on its own
// (#5325): Music and Videos play their files without Files and reach nothing
// else, and only Feeds opens the Feeds API.
func TestAppGrants_MusicVideosFeeds(t *testing.T) {
	h := newAppGrantHarness(t)
	writeFixtureFile(t, filepath.Join(h.filesDir, "shared", "clip.mp4"), []byte("not-a-video"))

	const (
		song       = "/api/v0/files/download?filePath=shared/song.mp3"
		clip       = "/api/v0/files/download?filePath=shared/clip.mp4"
		note       = "/api/v0/files/download?filePath=shared/note.docx"
		listing    = "/api/v0/files"
		archive    = "/api/v0/files/download-archive-file?filePath=shared/bundle.zip&entryPath=entry.jpg"
		tracks     = "/api/v0/music/tracks"
		songCover  = "/api/v0/thumbnails/shared/song.mp3"
		clipCover  = "/api/v0/thumbnails/shared/clip.mp4"
		photoCover = "/api/v0/thumbnails/shared/photo.jpg"
		formats    = "/api/v0/videos/transcode/formats"
		theater    = "/api/v0/playback/theater"
		feedList   = "/api/v0/feeds"
	)
	all := []string{song, clip, note, listing, archive, tracks, songCover, clipCover, photoCover, formats, theater, feedList}
	for _, tc := range []struct {
		app   string
		opens []string
	}{
		{authutil.AppMusic, []string{song, tracks, songCover, theater}},
		{authutil.AppVideos, []string{clip, clipCover, formats, theater}},
		{authutil.AppFeeds, []string{feedList}},
		{authutil.AppFiles, []string{song, clip, note, listing, archive, tracks, songCover, clipCover, photoCover, formats, theater}},
		{authutil.AppChat, nil},
	} {
		t.Run(tc.app, func(t *testing.T) {
			account := h.account(t, "only-"+tc.app, false, []string{tc.app})
			opens := make(map[string]bool, len(tc.opens))
			for _, target := range tc.opens {
				opens[target] = true
			}
			for _, target := range all {
				w := h.doJSON(http.MethodGet, target, account.token, nil)
				if !opens[target] {
					assertAppRefused(t, "GET "+target, w)
				} else if w.Code == http.StatusForbidden || w.Code == http.StatusUnauthorized {
					t.Errorf("GET %s = %d, want past the app gate; body = %s", target, w.Code, w.Body.String())
				}
			}
			assertAppRefusedUnlessFiles(t, h, tc.app, account)
		})
	}
}

// assertAppRefusedUnlessFiles checks that playing media never lets an account
// change it: deleting a file needs Files.
func assertAppRefusedUnlessFiles(t *testing.T, h *appGrantHarness, app string, account appGrantAccount) {
	t.Helper()
	if app == authutil.AppFiles {
		return
	}
	assertAppRefused(t, "upload", h.doMultipart(http.MethodPost, "/api/v0/files/upload/shared", account.token, "files", "new.mp3", []byte("hi")))
}

// TestNotifications_FeedEntriesNeedTheFeedsApp keeps the bell from linking to
// an app the account cannot open (#5325).
func TestNotifications_FeedEntriesNeedTheFeedsApp(t *testing.T) {
	h := newAppGrantHarness(t)
	for app, want := range map[string]bool{authutil.AppFeeds: true, authutil.AppChat: false} {
		account := h.account(t, "notified-"+app, false, []string{app})
		if _, err := h.database.Queries.CreateFeedNotificationBatch(context.Background(), db.CreateFeedNotificationBatchParams{
			UserID: account.id, Mode: "all", EntryCount: 2, FeedCount: 1, CreatedAt: time.Now(),
		}); err != nil {
			t.Fatal(err)
		}
		w := h.doJSON(http.MethodGet, "/api/v0/notifications", account.token, nil)
		if got := strings.Contains(w.Body.String(), "feed_new_entries"); w.Code != http.StatusOK || got != want {
			t.Errorf("%s: GET /notifications = %d, has feed_new_entries %v, want %v; body = %s", app, w.Code, got, want, w.Body.String())
		}
	}
}

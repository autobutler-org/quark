package music_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/vfs"

	"github.com/gin-gonic/gin"
)

// seedTrack is a library row to seed on the internal drive.
type seedTrack struct {
	path, title, artist, album, genre string
	trackNo                           int64
	cover                             bool
}

// library is split between a folder the member can read and one they cannot.
// Album "Mixed" has a track on each side; "Secret", its artist Cy and the
// Metal genre exist only on the private side.
var seedLibrary = []seedTrack{
	{path: "shared/mixed/1.flac", title: "Alpha", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 1},
	{path: "shared/mixed/2.flac", title: "Beta", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 2},
	{path: "shared/solo/1.flac", title: "Gamma", artist: "Bo", album: "Solo", genre: "Jazz", trackNo: 1},
	{path: "private/mixed/3.flac", title: "Delta", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 3, cover: true},
	{path: "private/secret/1.flac", title: "Epsilon", artist: "Cy", album: "Secret", genre: "Metal", trackNo: 1, cover: true},
}

// musicHarness serves the music routes over a migrated database and the real
// admin gate, acting as whoever principal names: the admin or a member who
// can read only "shared".
type musicHarness struct {
	engine    *gin.Engine
	database  *db.DatabaseSqlc
	principal *accessutil.Principal
	username  *string
	admin     accessutil.Principal
	member    accessutil.Principal
	// bus is what the music routes publish on.
	bus *eventbus.Bus
	// files is the internal drive the routes read.
	files vfs.VFS
}

func newMusicHarness(t *testing.T) musicHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	admin := testkit.CreateUser(t, database, "admin")
	if _, err := database.Queries.PromoteToAdmin(ctx, "admin"); err != nil {
		t.Fatal(err)
	}
	member := testkit.CreateUser(t, database, "member")
	testkit.GrantPathAccess(t, database, member.ID, "shared", accessutil.Read)
	for _, tr := range seedLibrary {
		row := db.UpsertMusicTrackParams{
			RelPath: tr.path, ScannerVersion: music.ScannerVersion,
			Title: tr.title, Artist: tr.artist, AlbumArtist: tr.artist, Album: tr.album,
			AlbumKey: tr.artist + "/" + tr.album, Genre: tr.genre,
			TrackNo:    sql.NullInt64{Int64: tr.trackNo, Valid: true},
			DurationMs: sql.NullInt64{Int64: 60_000, Valid: true},
		}
		if tr.cover {
			row.CoverSource, row.CoverKey = "embedded", "key-"+tr.album
		}
		if _, err := database.Queries.UpsertMusicTrack(ctx, row); err != nil {
			t.Fatal(err)
		}
	}
	// The queue runs nothing, so a queued scan stays pending.
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database})
	queue.Register(jobutil.RegisterParams{Kind: music.RescanKind, Handler: jobutil.Handler{}})

	h := musicHarness{
		database:  database,
		principal: &accessutil.Principal{},
		username:  new(string),
		admin:     accessutil.Principal{UserID: admin.ID, IsAdmin: true},
		member:    accessutil.Principal{UserID: member.ID},
		bus:       eventbus.New(),
		files:     store.Files,
	}
	h.as(h.admin)
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *h.principal }),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", *h.username)
			c.Next()
		}),
		testkit.WithRouter(music.NewRouter(music.Deps{
			Database:    database,
			EventBus:    h.bus,
			JobQueue:    queue,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
		testkit.WithAdminRouter(database, music.NewAdminRouter(music.AdminDeps{
			JobQueue: queue,
		})),
	)
	return h
}

// as makes the following requests come from p.
func (h musicHarness) as(p accessutil.Principal) {
	*h.principal = p
	*h.username = "member"
	if p.IsAdmin {
		*h.username = "admin"
	}
}

// get sends a GET and decodes a 200 into out. It returns the status.
func (h musicHarness) get(t *testing.T, path string, out any) int {
	t.Helper()
	return h.send(t, http.MethodGet, path, out)
}

func (h musicHarness) send(t *testing.T, method, path string, out any) int {
	t.Helper()
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, httptest.NewRequest(method, path, nil))
	if (w.Code == http.StatusOK || w.Code == http.StatusAccepted) && out != nil {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Code
}

func TestListTracks_HTTPMapping(t *testing.T) {
	h := newMusicHarness(t)
	cases := []struct {
		name   string
		member bool
		query  string
		wantN  int
		total  int
		first  string
	}{
		{name: "default", query: "", wantN: 5, total: 5, first: "Alpha"},
		{name: "member access forwarded", member: true, query: "", wantN: 3, total: 3, first: "Alpha"},
		{name: "sort and order", query: "?sort=title&order=desc", wantN: 5, total: 5, first: "Gamma"},
		{name: "offset and limit", query: "?sort=title&offset=1&limit=2", wantN: 2, total: 5, first: "Beta"},
		{name: "artist filter", query: "?artist=ann", wantN: 3, total: 3, first: "Alpha"},
		{name: "genre filter", query: "?genre=metal", wantN: 1, total: 1, first: "Epsilon"},
		{name: "albumKey filter", member: true, query: "?albumKey=Ann/Mixed", wantN: 2, total: 2, first: "Alpha"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			h.as(h.admin)
			if tc.member {
				h.as(h.member)
			}
			var got music.TracksResponse
			if code := h.get(t, "/api/v1/music/tracks"+tc.query, &got); code != http.StatusOK {
				t.Fatalf("status = %d, want 200", code)
			}
			if len(got.Tracks) != tc.wantN || got.Total != tc.total {
				t.Fatalf("got %d tracks (total %d), want %d (total %d)", len(got.Tracks), got.Total, tc.wantN, tc.total)
			}
			if tc.wantN > 0 && got.Tracks[0].Title != tc.first {
				t.Errorf("first track = %q, want %q", got.Tracks[0].Title, tc.first)
			}
		})
	}
	for _, query := range []string{"?sort=bogus", "?order=sideways", "?limit=-1", "?offset=x"} {
		if code := h.get(t, "/api/v1/music/tracks"+query, nil); code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400", query, code)
		}
	}
}

func TestBrowseAndSearch_HTTPMapping(t *testing.T) {
	h := newMusicHarness(t)

	var albums music.AlbumsResponse
	if code := h.get(t, "/api/v1/music/albums?artist=BO", &albums); code != http.StatusOK || albums.Total != 1 || len(albums.Albums) != 1 {
		t.Errorf("GET /music/albums?artist=BO = %d total=%d len=%d, want 200 with 1 album", code, albums.Total, len(albums.Albums))
	}
	h.as(h.member)
	albums = music.AlbumsResponse{}
	if code := h.get(t, "/api/v1/music/albums", &albums); code != http.StatusOK || albums.Total != 2 {
		t.Errorf("member GET /music/albums = %d total=%d, want 200 with 2 albums", code, albums.Total)
	}

	var artists music.ArtistsResponse
	if code := h.get(t, "/api/v1/music/artists?offset=1&limit=1", &artists); code != http.StatusOK || len(artists.Artists) != 1 || artists.Total != 2 {
		t.Errorf("member GET /music/artists paged = %d len=%d total=%d, want 200 with 1 of 2", code, len(artists.Artists), artists.Total)
	}

	var genres music.GenresResponse
	if code := h.get(t, "/api/v1/music/genres", &genres); code != http.StatusOK || len(genres.Genres) != 2 {
		t.Errorf("member GET /music/genres = %d len=%d, want 200 with 2 genres", code, len(genres.Genres))
	}

	var search music.SearchResponse
	if code := h.get(t, "/api/v1/music/search?q=ann", &search); code != http.StatusOK || len(search.Results) != 2 {
		t.Errorf("member GET /music/search?q=ann = %d len=%d, want 200 with 2 results", code, len(search.Results))
	}

	for _, path := range []string{
		"/api/v1/music/albums?limit=many",
		"/api/v1/music/search?q=",
		"/api/v1/music/search?q=%20",
		"/api/v1/music/search?q=ann&limit=x",
	} {
		if code := h.get(t, path, nil); code != http.StatusBadRequest {
			t.Errorf("GET %s = %d, want 400", path, code)
		}
	}
}

func TestStatusAndRescan(t *testing.T) {
	h := newMusicHarness(t)
	var status music.StatusResult
	if code := h.get(t, "/api/v1/music/status", &status); code != http.StatusOK || status.TrackCount != 5 || status.ScanJobID != nil {
		t.Fatalf("admin status = %d %+v, want 5 tracks and no scan", code, status)
	}

	// Only an admin may queue a scan; the member's request queues nothing.
	h.as(h.member)
	if code := h.send(t, http.MethodPost, "/api/v1/music/rescan", nil); code != http.StatusForbidden {
		t.Fatalf("member rescan = %d, want 403", code)
	}
	status = music.StatusResult{}
	if code := h.get(t, "/api/v1/music/status", &status); code != http.StatusOK || status.TrackCount != 3 || status.ScanJobID != nil {
		t.Fatalf("member status = %d %+v, want 3 tracks and no scan", code, status)
	}

	h.as(h.admin)
	var job jobutil.Job
	if code := h.send(t, http.MethodPost, "/api/v1/music/rescan", &job); code != http.StatusAccepted {
		t.Fatalf("admin rescan = %d, want 202", code)
	}
	if job.Kind != music.RescanKind || job.Status != jobutil.StatusPending {
		t.Errorf("rescan queued %+v, want a pending %s job", job, music.RescanKind)
	}

	// Anyone's status names the scan in progress.
	h.as(h.member)
	status = music.StatusResult{}
	if code := h.get(t, "/api/v1/music/status", &status); code != http.StatusOK || status.ScanJobID == nil || *status.ScanJobID != job.ID {
		t.Errorf("status while scanning = %d %+v, want scan job %d", code, status, job.ID)
	}
}

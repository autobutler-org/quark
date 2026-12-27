package music_test

// cspell:ignore REPLAYGAIN

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strconv"
	"strings"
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

// track is a row to seed.
type track struct {
	path, title, artist, album, genre string
	trackNo, year                     int
	cover                             bool
}

// seed stores tracks on the USB drive, keyed the way a scan keys them.
func seed(t *testing.T, sqlDB *sql.DB, tracks ...track) {
	t.Helper()
	fsys := memFS(t, nil)
	for _, tr := range tracks {
		var picture []byte
		if tr.cover {
			picture = []byte("art of " + tr.album)
		}
		comments := []string{"TITLE=" + tr.title, "ARTIST=" + tr.artist, "ALBUM=" + tr.album, "GENRE=" + tr.genre}
		if tr.trackNo > 0 {
			comments = append(comments, "TRACKNUMBER="+string(rune('0'+tr.trackNo)))
		}
		if tr.year > 0 {
			comments = append(comments, "DATE="+strconv.Itoa(tr.year))
		}
		write(t, fsys, tr.path, flacFile(60, picture, comments...))
		if _, err := music.IndexTrack(music.IndexTrackParams{
			Ctx: context.Background(), DB: sqlDB, FS: fsys, Serial: usbSerial, RelPath: tr.path,
		}); err != nil {
			t.Fatal(err)
		}
	}
}

// library is a small library split between a shared and a private folder.
// Album "Mixed" has tracks on both sides.
func library(t *testing.T) *db.DatabaseSqlc {
	t.Helper()
	database := newDB(t)
	seed(t, database.Db, libraryTracks...)
	return database
}

// libraryTracks is what library seeds.
var libraryTracks = []track{
	{path: "shared/mixed/1.flac", title: "Alpha", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 1, year: 2001},
	{path: "shared/mixed/2.flac", title: "beta", artist: "Ann", album: "Mixed", genre: "rock", trackNo: 2},
	{path: "shared/solo/1.flac", title: "Gamma", artist: "Bo", album: "Solo", genre: "Jazz", trackNo: 1, year: 1990},
	{path: "private/mixed/3.flac", title: "Delta", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 3, year: 1980, cover: true},
	{path: "private/secret/1.flac", title: "Epsilon", artist: "Cy", album: "Secret", genre: "Metal", trackNo: 1, cover: true},
}

// mixedCaseTracks spell one album, artist and genre two ways. The lowercase
// spelling is indexed first, so it is the one shown, though "Rock" sorts
// before "rock" by byte and after it in a locale collation (#3306).
var mixedCaseTracks = []track{
	{path: "case/1.flac", title: "One", artist: "ann", album: "mixed", genre: "rock", trackNo: 1},
	{path: "case/2.flac", title: "Two", artist: "Ann", album: "Mixed", genre: "Rock", trackNo: 2},
	{path: "case/3.flac", title: "Three", artist: "ANN", album: "MIXED", genre: "ROCK", trackNo: 3},
}

func titles(tracks []music.Track) []string {
	out := make([]string, 0, len(tracks))
	for _, tr := range tracks {
		out = append(out, tr.Title)
	}
	return out
}

// TestListTracks_SortsPagesAndFilters checks the admin's SQL path: sorts,
// direction, filters and the total.
func TestListTracks_SortsPagesAndFilters(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	ann, rock := "ANN", "ROCK"
	cases := []struct {
		name   string
		params music.ListTracksParams
		want   []string
		total  int
	}{
		{"album order", music.ListTracksParams{}, []string{"Alpha", "beta", "Delta", "Gamma", "Epsilon"}, 5},
		{"title", music.ListTracksParams{Sort: music.SortTitle}, []string{"Alpha", "beta", "Delta", "Epsilon", "Gamma"}, 5},
		{"title descending", music.ListTracksParams{Sort: music.SortTitle, Descending: true}, []string{"Gamma", "Epsilon", "Delta", "beta", "Alpha"}, 5},
		{"year", music.ListTracksParams{Sort: music.SortYear}, []string{"beta", "Epsilon", "Delta", "Gamma", "Alpha"}, 5},
		{"page", music.ListTracksParams{Sort: music.SortTitle, Offset: 1, Limit: 2}, []string{"beta", "Delta"}, 5},
		{"artist filter", music.ListTracksParams{Artist: &ann}, []string{"Alpha", "beta", "Delta"}, 3},
		{"genre filter", music.ListTracksParams{Genre: &rock, Sort: music.SortTitle}, []string{"Alpha", "beta", "Delta"}, 3},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			c.params.Ctx, c.params.DB, c.params.Access = ctx, database.Db, adminAccess(t)
			got, err := music.ListTracks(c.params)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(titles(got.Tracks), c.want) || got.Total != c.total {
				t.Errorf("tracks %v total %d, want %v total %d", titles(got.Tracks), got.Total, c.want, c.total)
			}
		})
	}

	_, err := music.ListTracks(music.ListTracksParams{Ctx: ctx, DB: database.Db, Access: adminAccess(t), Sort: "bogus"})
	if !errors.Is(err, music.ErrInvalidSort) {
		t.Errorf("unknown sort err = %v, want ErrInvalidSort", err)
	}
}

// TestBrowse_MemberSeesOnlyReadableTracks checks that a non-admin's tracks,
// counts, years and covers come only from what they can read.
func TestBrowse_MemberSeesOnlyReadableTracks(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	member := memberAccess(t, database, "shared")

	tracks, err := music.ListTracks(music.ListTracksParams{Ctx: ctx, DB: database.Db, Access: member, Sort: music.SortTitle, Offset: 1, Limit: 1})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(titles(tracks.Tracks), []string{"beta"}) || tracks.Total != 3 {
		t.Errorf("member tracks %v total %d, want [beta] of 3", titles(tracks.Tracks), tracks.Total)
	}

	albums, err := music.ListAlbums(music.ListAlbumsParams{Ctx: ctx, DB: database.Db, Access: member})
	if err != nil {
		t.Fatal(err)
	}
	if albums.Total != 2 || len(albums.Albums) != 2 {
		t.Fatalf("member albums = %+v, want Mixed and Solo", albums)
	}
	mixed := albums.Albums[0]
	if mixed.Title != "Mixed" || mixed.TrackCount != 2 || mixed.DurationMs != 120_000 || mixed.Year != 2001 {
		t.Errorf("Mixed = %+v, want 2 tracks, 120 s, year 2001 from the shared tracks only", mixed)
	}
	if mixed.CoverPath != "shared/mixed/1.flac" || mixed.CoverSerial != usbSerial {
		t.Errorf("Mixed cover = %s:%s, want a shared track, not the private one with art", mixed.CoverSerial, mixed.CoverPath)
	}

	artists, err := music.ListArtists(music.ListArtistsParams{Ctx: ctx, DB: database.Db, Access: member})
	if err != nil {
		t.Fatal(err)
	}
	wantArtists := []music.Artist{
		{Name: "Ann", AlbumCount: 1, TrackCount: 2, CoverSerial: usbSerial, CoverPath: "shared/mixed/1.flac"},
		{Name: "Bo", AlbumCount: 1, TrackCount: 1, CoverSerial: usbSerial, CoverPath: "shared/solo/1.flac"},
	}
	if !reflect.DeepEqual(artists.Artists, wantArtists) || artists.Total != 2 {
		t.Errorf("member artists = %+v, want %+v", artists, wantArtists)
	}

	genres, err := music.ListGenres(music.ListGenresParams{Ctx: ctx, DB: database.Db, Access: member})
	if err != nil {
		t.Fatal(err)
	}
	wantGenres := []music.Genre{{Name: "Jazz", TrackCount: 1}, {Name: "Rock", TrackCount: 2}}
	if !reflect.DeepEqual(genres.Genres, wantGenres) {
		t.Errorf("member genres = %+v, want %+v", genres.Genres, wantGenres)
	}
}

// TestBrowse_FullAccessMatchesAdmin holds the Go aggregation to the SQL one:
// a member who can read the whole drive sees exactly what an admin sees.
func TestBrowse_FullAccessMatchesAdmin(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	admin, member := adminAccess(t), memberAccess(t, database, "")
	ann := "ann"

	for name, list := range map[string]func(accessutil.Access) (any, error){
		"tracks": func(a accessutil.Access) (any, error) {
			return music.ListTracks(music.ListTracksParams{Ctx: ctx, DB: database.Db, Access: a, Sort: music.SortYear, Descending: true, Limit: 3})
		},
		"albums": func(a accessutil.Access) (any, error) {
			return music.ListAlbums(music.ListAlbumsParams{Ctx: ctx, DB: database.Db, Access: a})
		},
		"albums by artist": func(a accessutil.Access) (any, error) {
			return music.ListAlbums(music.ListAlbumsParams{Ctx: ctx, DB: database.Db, Access: a, Artist: &ann})
		},
		"artists": func(a accessutil.Access) (any, error) {
			return music.ListArtists(music.ListArtistsParams{Ctx: ctx, DB: database.Db, Access: a, Offset: 1, Limit: 1})
		},
		"genres": func(a accessutil.Access) (any, error) {
			return music.ListGenres(music.ListGenresParams{Ctx: ctx, DB: database.Db, Access: a})
		},
	} {
		t.Run(name, func(t *testing.T) {
			want, err := list(admin)
			if err != nil {
				t.Fatal(err)
			}
			got, err := list(member)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(got, want) {
				t.Errorf("member sees %+v\nadmin sees  %+v", got, want)
			}
		})
	}
}

// TestBrowse_ShowsFirstIndexedSpelling checks a group's displayed name is
// the spelling on its lowest id, for an admin's SQL and a member's Go
// aggregation alike, so it does not depend on an engine's collation (#3306).
func TestBrowse_ShowsFirstIndexedSpelling(t *testing.T) {
	database := newDB(t)
	seed(t, database.Db, mixedCaseTracks...)
	ctx := context.Background()
	for name, access := range map[string]accessutil.Access{"admin": adminAccess(t), "member": memberAccess(t, database, "")} {
		t.Run(name, func(t *testing.T) {
			albums, err := music.ListAlbums(music.ListAlbumsParams{Ctx: ctx, DB: database.Db, Access: access})
			if err != nil {
				t.Fatal(err)
			}
			if len(albums.Albums) != 1 || albums.Albums[0].Title != "mixed" || albums.Albums[0].AlbumArtist != "ann" {
				t.Errorf("albums = %+v, want one album \"mixed\" by \"ann\"", albums.Albums)
			}
			artists, err := music.ListArtists(music.ListArtistsParams{Ctx: ctx, DB: database.Db, Access: access})
			if err != nil {
				t.Fatal(err)
			}
			if len(artists.Artists) != 1 || artists.Artists[0].Name != "ann" {
				t.Errorf("artists = %+v, want one artist \"ann\"", artists.Artists)
			}
			genres, err := music.ListGenres(music.ListGenresParams{Ctx: ctx, DB: database.Db, Access: access})
			if err != nil {
				t.Fatal(err)
			}
			if want := []music.Genre{{Name: "rock", TrackCount: 3}}; !reflect.DeepEqual(genres.Genres, want) {
				t.Errorf("genres = %+v, want %+v", genres.Genres, want)
			}
		})
	}
}

// TestBrowse_NobodySeesNothing denies a member with no grants every track.
func TestBrowse_NobodySeesNothing(t *testing.T) {
	database := library(t)
	member := memberAccess(t, database)
	albums, err := music.ListAlbums(music.ListAlbumsParams{Ctx: context.Background(), DB: database.Db, Access: member})
	if err != nil || albums.Total != 0 || len(albums.Albums) != 0 {
		t.Errorf("ListAlbums = %+v, %v; want nothing", albums, err)
	}
}

// TestBrowse_OversizedLimitIsClamped checks that a huge caller limit neither
// allocates that much nor returns more than the library holds.
func TestBrowse_OversizedLimitIsClamped(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	for name, access := range map[string]accessutil.Access{"admin": adminAccess(t), "member": memberAccess(t, database, "shared")} {
		t.Run(name, func(t *testing.T) {
			got, err := music.ListTracks(music.ListTracksParams{Ctx: ctx, DB: database.Db, Access: access, Sort: music.SortTitle, Limit: math.MaxInt})
			if err != nil {
				t.Fatal(err)
			}
			if len(got.Tracks) != got.Total || len(got.Tracks) > music.MaxLimit {
				t.Errorf("got %d tracks of %d, want all and at most %d", len(got.Tracks), got.Total, music.MaxLimit)
			}
		})
	}
}

// TestSearch_MatchesTagsWithinAccess finds tracks by any tag, honors a column
// filter, folds accents, and never returns a track the caller cannot read.
func TestSearch_MatchesTagsWithinAccess(t *testing.T) {
	database := library(t)
	seed(t, database.Db, track{path: "shared/cafe/1.flac", title: "Café Song", artist: "Dee", album: "Cafés", genre: "Pop"})
	ctx := context.Background()
	admin, shared := adminAccess(t), memberAccess(t, database, "shared")
	search := func(query string, member bool) []string {
		t.Helper()
		access := admin
		if member {
			access = shared
		}
		got, err := music.Search(music.SearchParams{Ctx: ctx, DB: database.Db, Access: access, Query: query})
		if err != nil {
			t.Fatalf("Search(%q): %v", query, err)
		}
		out := []string{}
		for _, r := range got.Results {
			out = append(out, r.Track.Title)
			if !strings.Contains(r.Snippet, "<b>") {
				t.Errorf("snippet %q has no highlighted match", r.Snippet)
			}
		}
		return out
	}

	if got := search("ann", false); len(got) != 3 {
		t.Errorf("admin search ann = %v, want the three Ann tracks", got)
	}
	if got := search("ann", true); len(got) != 2 {
		t.Errorf("member search ann = %v, want only the two shared Ann tracks", got)
	}
	if got := search("secret", true); len(got) != 0 {
		t.Errorf("member search secret = %v, want nothing from the private folder", got)
	}
	if got := search("genre:jazz", false); len(got) != 1 || got[0] != "Gamma" {
		t.Errorf("search genre:jazz = %v, want [Gamma]", got)
	}
	if got := search("cafe", true); len(got) != 1 || got[0] != "Café Song" {
		t.Errorf("search cafe = %v, want the accented track", got)
	}
	if got := search(`odd "quote`, false); len(got) != 0 {
		t.Errorf("search with a stray quote = %v, want no matches and no error", got)
	}
}

// scanQueue is a queue that knows the rescan kind but runs nothing, so a
// queued scan stays pending until the test settles it.
func scanQueue(database *db.DatabaseSqlc) *jobutil.Queue {
	queue := jobutil.NewQueue(jobutil.NewQueueParams{Database: database})
	queue.Register(jobutil.RegisterParams{Kind: music.RescanKind, Handler: jobutil.Handler{}})
	return queue
}

// completeJob runs a pending job to completion the way an instance would.
func completeJob(t *testing.T, database *db.DatabaseSqlc, id int64) {
	t.Helper()
	ctx := context.Background()
	if _, err := database.Queries.ClaimJob(ctx, db.ClaimJobParams{Owner: "test", ID: id, LaneLimit: 1}); err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.FinishJob(ctx, db.FinishJobParams{Status: string(jobutil.StatusCompleted), Progress: 1, ID: id, Owner: "test"}); err != nil {
		t.Fatal(err)
	}
}

// TestStatus_CountsReadableTracksAndReportsScans follows a library from no
// scan on record through a finished scan and a second one queued, and checks
// that a member's count covers only what they can read.
func TestStatus_CountsReadableTracksAndReportsScans(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	queue := scanQueue(database)
	status := func(t *testing.T, params music.StatusParams) music.StatusResult {
		t.Helper()
		params.Ctx, params.DB = ctx, database.Db
		got, err := music.Status(params)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}

	got := status(t, music.StatusParams{Access: adminAccess(t), Jobs: queue})
	if got.TrackCount != 5 || got.LastScanAt != nil || got.ScanJobID != nil {
		t.Fatalf("before any scan = %+v, want 5 tracks and no scan", got)
	}
	if got := status(t, music.StatusParams{Access: memberAccess(t, database, "shared")}); got.TrackCount != 3 {
		t.Errorf("member TrackCount = %d, want 3", got.TrackCount)
	}

	first, err := music.Rescan(music.RescanParams{Ctx: ctx, Jobs: queue})
	if err != nil {
		t.Fatal(err)
	}
	if first.Job.Kind != music.RescanKind || first.Job.Status != jobutil.StatusPending {
		t.Fatalf("Rescan queued %+v, want a pending %s job", first.Job, music.RescanKind)
	}
	got = status(t, music.StatusParams{Access: adminAccess(t), Jobs: queue})
	if got.ScanJobID == nil || *got.ScanJobID != first.Job.ID || got.LastScanAt != nil {
		t.Fatalf("while scanning = %+v, want scan job %d and no last scan", got, first.Job.ID)
	}

	completeJob(t, database, first.Job.ID)
	second, err := music.Rescan(music.RescanParams{Ctx: ctx, Jobs: queue})
	if err != nil {
		t.Fatal(err)
	}
	got = status(t, music.StatusParams{Access: adminAccess(t), Jobs: queue})
	if got.LastScanAt == nil {
		t.Error("LastScanAt is nil after a completed scan")
	}
	if got.ScanJobID == nil || *got.ScanJobID != second.Job.ID {
		t.Errorf("ScanJobID = %v, want %d", got.ScanJobID, second.Job.ID)
	}
}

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

func TestGainRoute(t *testing.T) {
	h := newMusicHarness(t)
	write(t, h.files, "shared/song.flac", flacFile(10, nil, "TITLE=Song",
		"REPLAYGAIN_TRACK_GAIN=-6.5 dB", "REPLAYGAIN_ALBUM_GAIN=-8 dB", "REPLAYGAIN_ALBUM_PEAK=0.9"))
	write(t, h.files, "shared/plain.flac", flacFile(10, nil, "TITLE=Plain"))
	write(t, h.files, "private/song.flac", flacFile(10, nil, "REPLAYGAIN_TRACK_GAIN=-1 dB"))
	h.as(h.member)

	var got music.GainResponse
	if code := h.get(t, "/api/v1/music/gain?relPath=shared/song.flac", &got); code != http.StatusOK {
		t.Fatalf("status = %d, want 200", code)
	}
	g := got.Gain
	if g == nil || g.TrackGainDB == nil || *g.TrackGainDB != -6.5 || g.TrackPeak != nil ||
		g.AlbumGainDB == nil || *g.AlbumGainDB != -8 || g.AlbumPeak == nil || *g.AlbumPeak != 0.9 {
		t.Errorf("gain = %+v, want track -6.5 dB, no track peak, album -8 dB peak 0.9", g)
	}

	got = music.GainResponse{Gain: &music.Gain{}}
	if code := h.get(t, "/api/v1/music/gain?relPath=shared/plain.flac", &got); code != http.StatusOK || got.Gain != nil {
		t.Errorf("untagged: status %d, gain %+v; want 200 and null", code, got.Gain)
	}

	for query, want := range map[string]int{
		"relPath=private/song.flac": http.StatusNotFound,
		"relPath=shared/gone.flac":  http.StatusNotFound,
		"relPath=shared/notes.txt":  http.StatusBadRequest,
		"":                          http.StatusBadRequest,
	} {
		if code := h.get(t, "/api/v1/music/gain?"+query, nil); code != want {
			t.Errorf("%q: status = %d, want %d", query, code, want)
		}
	}
}
